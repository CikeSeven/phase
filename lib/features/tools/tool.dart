import '../workspace/workspace_file_access.dart';

import 'dart:async';

import '../../../data/models/attachment.dart';
import '../../../data/models/chat_request.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/tool_call_record.dart';

/// 工具可选 `description` 参数的 Schema 定义：用于界面简洁展示调用目的。
const toolDescriptionSchemaProperty = <String, dynamic>{
  'type': 'string',
  'description': '简短说明本次调用的目的（用于界面展示）',
};

/// 读取工具参数中的简短调用目的；空字符串或非字符串视为未提供。
String? readToolDescription(Map<String, dynamic> arguments) {
  final raw = arguments['description'];
  if (raw is! String) return null;
  final normalized = raw
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return normalized.isEmpty ? null : normalized;
}

/// 移除仅用于界面展示的 `description` 字段，避免透传给原生执行协议。
Map<String, dynamic> stripToolDescription(Map<String, dynamic> arguments) =>
    arguments.containsKey('description')
    ? ({...arguments}..remove('description'))
    : arguments;

/// 工具需要的存储能力：读会话附件、定位产物目录、登记产物。
abstract interface class ToolStorage {
  /// 本会话可读的附件。
  Future<List<Attachment>> attachments(String conversationId);

  /// 本会话产物目录（应用私有，按会话隔离）。
  String artifactsDirectory(String conversationId);

  /// 把产物文件登记成附件，返回附件记录。
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  });

  /// 把内存中的字节登记成附件（截断的响应正文等）。
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  });
}

/// 一次工具调用可用的上下文：会话、运行、本次调用与附件访问。
class ToolContext {
  const ToolContext({
    required this.conversationId,
    required this.runId,
    required this.toolCallId,
    required this.storage,
    required this.attachments,
    this.workspaceDirectory = '',
    this.fileAccess,
    this.confirmed = false,
    this.permissionGrant,
    this.checkPermission,
    this.remainingContextBudgetBytes,
    this.markExternalActionDispatched,
  });

  final bool confirmed;
  final PermissionGrant? permissionGrant;
  final Future<void> Function()? checkPermission;

  /// 当前请求剩余的可用上下文字节预算（供 `mcp_search` / `tool_search` 做超大 Schema 预算保护）。
  final int? remainingContextBudgetBytes;

  /// 由支持精确派发上报的工具（如 MCP / HTTP）在真正发出外部请求前调用，
  /// 用于将「鉴权/建连前取消」与「已派发外部动作后结果不明」严格区分。
  final void Function()? markExternalActionDispatched;
  final String conversationId;
  final String runId;

  /// 本次调用的应用侧 id：产物、日志与界面都用它关联。
  final String toolCallId;

  final ToolStorage storage;

  /// 当前会话的附件；原件引用独立于环境中的文件路径。
  final List<Attachment> attachments;

  /// 当前会话的宿主目录；环境路径由 fileAccess 的工具视图解释。
  final String workspaceDirectory;
  final WorkspaceFileAccess? fileAccess;

  String get artifactsDirectory => storage.artifactsDirectory(conversationId);

  /// 按引用（附件 id 或文件名）找到附件。
  Attachment? attachmentBy(String reference) {
    for (final attachment in attachments) {
      if (attachment.id == reference) return attachment;
    }
    for (final attachment in attachments) {
      if (attachment.name == reference) return attachment;
    }
    return null;
  }
}

/// 工具执行结果：成功、失败或取消，附带实际响应、产物与错误说明。
class ToolOutcome {
  const ToolOutcome({
    required this.ok,
    required this.content,
    this.artifacts = const [],
    this.errorCode,
    this.cancelled = false,
  });

  const ToolOutcome.success(this.content, {this.artifacts = const []})
    : ok = true,
      cancelled = false,
      errorCode = null;

  const ToolOutcome.failure(this.content, {this.errorCode})
    : ok = false,
      cancelled = false,
      artifacts = const [];

  const ToolOutcome.cancelled(this.content)
    : ok = false,
      cancelled = true,
      errorCode = 'cancelled',
      artifacts = const [];

  final bool ok;
  final String content;

  /// 产物附件 id（写文件、下载等）。
  final List<String> artifacts;
  final String? errorCode;

  final bool cancelled;
}

/// 本次工具执行中的同步进度上报；执行收口或取消后丢弃迟到更新。
typedef ToolProgress = void Function(String message);

/// 一个可被模型调用的工具。
abstract class Tool {
  const Tool();

  ExecutionChannel get channel => ExecutionChannel.app;
  String get policyKey => name;
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    definitionRevision: definitionDigest([name, description, inputSchema]),
  );

  /// 权限授权与修订锁定使用的实际来源身份；代理工具（如 `mcp_call`）可覆写为底层目标工具的 [ToolSource]。
  ToolSource effectiveSourceFor(Map<String, dynamic> arguments) => source;
  ToolSnapshot get snapshot => ToolSnapshot(
    name: name,
    description: description,
    inputSchema: inputSchema,
    source: source,
    promptSnippet: promptSnippet,
    promptGuidelines: promptGuidelines,
  );

  bool usesPlatform(Map<String, dynamic> arguments) =>
      channel != ExecutionChannel.app;

  String get name;
  String get description;
  String? get promptSnippet => null;
  List<String> get promptGuidelines => const [];

  /// JSON Schema 形式的参数定义。
  Map<String, dynamic> get inputSchema;

  /// 执行需要的通道能力（文件、网络、系统信息等）。
  Set<String> get requiredCapabilities;

  /// 审批模式的宿主默认策略；最终授权统一由会话模式决定。
  ToolPolicy get defaultPolicy;

  /// 确认页展示给用户的一句话动作摘要。
  String describeAction(Map<String, dynamic> arguments);

  /// 是否由工具自身在真正发出不可逆外部动作（RPC/HTTP）前主动调用 [ToolContext.markExternalActionDispatched]。
  bool get reportsExternalDispatch => false;

  /// Additional semantic validation before confirmation and platform preparation.
  String? validateArguments(Map<String, dynamic> arguments) => null;

  /// 执行工具；抛异常按失败处理，超时与用户停止由调用方取消。
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  });
}

/// 协作式取消：工具在长任务里轮询它，停止时本轮的模型请求与动作一起结束。
class RunCancellation {
  RunCancellation();

  final _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  /// 等待取消；已取消时立即返回，供工具在分段之间让出控制权。
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }

  /// 已取消时抛出，让调用方走统一的停止路径。
  void throwIfCancelled() {
    if (isCancelled) throw const ToolCancelled();
  }
}

class ToolCancelled implements Exception {
  const ToolCancelled();
}

/// 参数读取辅助：缺失或类型不符时抛出明确的参数错误。
class ToolArguments {
  ToolArguments(this.raw, this.toolName);

  final Map<String, dynamic> raw;
  final String toolName;

  String string(String key, {bool required = true, String? fallback}) {
    final value = raw[key];
    if (value is String && value.trim().isNotEmpty) return value;
    if (!required && fallback != null) return fallback;
    throw ToolArgumentException(toolName, '缺少参数 $key');
  }

  String? optionalString(String key) {
    final value = raw[key];
    return value is String && value.isNotEmpty ? value : null;
  }

  int? optionalInt(String key) {
    final value = raw[key];
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  bool boolValue(String key, {bool fallback = false}) {
    final value = raw[key];
    if (value is bool) return value;
    if (value is String) return value.toLowerCase() == 'true';
    return fallback;
  }

  /// 只保留声明过的参数，避免把未定义字段带进执行。
  Map<String, dynamic> allow(Iterable<String> keys) => {
    for (final key in keys)
      if (raw.containsKey(key)) key: raw[key],
  };
}

/// 参数错误：模型给错参数时如实返回失败，不尝试从文本里猜命令。
class ToolArgumentException implements Exception {
  const ToolArgumentException(this.toolName, this.message);

  final String toolName;
  final String message;

  @override
  String toString() => '参数错误（$toolName）：$message';
}

/// 当前本地时间与时区。
class SystemInfoTool extends Tool {
  const SystemInfoTool();

  @override
  String get name => 'system_info';

  @override
  String get description => '查询当前本地时间、时区和 UTC 偏移。';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {},
    'additionalProperties': false,
  };

  @override
  Set<String> get requiredCapabilities => const {'system_info'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) => '读取当前时间与时区';

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final now = DateTime.now();
    final local = now.toLocal();
    return ToolOutcome.success(
      '当前时间：${local.toIso8601String()}（时区 ${local.timeZoneName}，'
      'UTC 偏移 ${local.timeZoneOffset.inMinutes} 分钟）',
    );
  }
}

/// 按名称注册工具；未注册的工具名不会被执行。
class ToolRegistry {
  ToolRegistry(Iterable<Tool> tools) : _tools = {} {
    for (final tool in tools) {
      if (_tools.containsKey(tool.name)) {
        throw ArgumentError('Duplicate tool name: ${tool.name}');
      }
      _tools[tool.name] = tool;
    }
  }

  final Map<String, Tool> _tools;

  Iterable<Tool> get tools => _tools.values;

  Tool? byName(String name) => _tools[name];

  bool contains(String name) => _tools.containsKey(name);

  /// 定义展示与执行授权分离；固定目录可包含当前模式禁止执行的工具。
  List<ToolDefinition> definitionsFor(
    Set<String> enabledTools,
    Map<String, ToolPolicy> overrides, {
    bool includeDenied = false,
  }) {
    return <ToolDefinition>[
      for (final tool in _tools.values)
        if (enabledTools.contains(tool.name) &&
            (includeDenied ||
                policyFor(tool, enabledTools, overrides) != ToolPolicy.deny))
          _DefinitionOf(tool),
    ]..sort((a, b) => a.name.compareTo(b.name));
  }

  /// 先校验运行工具范围，再应用由模式生成的策略快照。
  ToolPolicy policyFor(
    Tool tool,
    Set<String> enabledTools,
    Map<String, ToolPolicy> overrides,
  ) {
    if (!enabledTools.contains(tool.name)) return ToolPolicy.deny;
    return overrides[tool.policyKey] ??
        (tool.policyKey == tool.name ? tool.defaultPolicy : ToolPolicy.deny);
  }
}

/// 把 [Tool] 适配成协议层需要的定义。
class _DefinitionOf implements ToolDefinition {
  const _DefinitionOf(this._tool);

  final Tool _tool;

  @override
  String get name => _tool.name;

  @override
  String get description => _tool.description;

  @override
  Map<String, dynamic> get inputSchema => _tool.inputSchema;

  @override
  Set<String> get requiredCapabilities => _tool.requiredCapabilities;

  @override
  ToolPolicy get defaultPolicy => _tool.defaultPolicy;

  @override
  String describeAction(Map<String, dynamic> arguments) =>
      _tool.describeAction(arguments);
}
