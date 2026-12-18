import 'dart:convert';

import '../../core/error/failure.dart';
import '../../data/models/provider_gateway.dart';
import '../../data/models/provider_profile.dart';
import '../../data/models/tool_policy.dart';
import '../../data/models/tool_source.dart';
import '../../data/models/web_search_settings.dart';
import '../../data/repositories/provider_credential_resolver.dart';
import '../../data/repositories/web_search_repository.dart';
import '../tools/tool.dart';
import 'web_tools.dart';

/// 供应商直连搜索工具：保持 `web_search` 工具名与入参契约，
/// 直接调用当前供应商的独立搜索端点（如 DeepSeek `/v1/tools/search` 或 Codex `/alpha/search`）。
class ProviderDirectWebSearchTool extends WebSearchTool {
  const ProviderDirectWebSearchTool({
    required WebSearchRepository repository,
    required WebSearchSettings settings,
    required this.providerProfile,
    required this.modelId,
    required this.nativeSearch,
    required this.credentials,
  }) : super(repository, settings);

  final ProviderProfile providerProfile;
  final String modelId;
  final ResolvedNativeSearch nativeSearch;
  final ProviderCredentialResolver credentials;

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final validation = validateArguments(arguments);
    if (validation != null) {
      return ToolOutcome.failure(validation, errorCode: 'invalidArguments');
    }
    onProgress?.call('正在通过当前供应商搜索网页');
    final rawMax = arguments['max_results'] ?? arguments['maxResults'];
    final requestedMax = rawMax is num ? rawMax.toInt() : null;
    final effectiveMax = requestedMax?.clamp(1, 20) ?? settings.maxResults;
    try {
      final resolvedCreds = await credentials.resolve(providerProfile);
      cancellation.throwIfCancelled();
      final result = await repository.searchWithDirectProvider(
        snapshot: settings,
        nativeSearch: nativeSearch,
        providerBaseUrl: providerProfile.baseUrl,
        modelId: modelId,
        credentials: resolvedCreds,
        queries: (arguments['queries'] as List).cast<String>(),
        maxResults: effectiveMax,
        cancellation: cancellation.whenCancelled,
      );
      cancellation.throwIfCancelled();
      return ToolOutcome.success(jsonEncode(result.toJson()));
    } on WebFailure catch (failure) {
      return failure.code == 'cancelled'
          ? ToolOutcome.cancelled(failure.userMessage)
          : ToolOutcome.failure(failure.userMessage, errorCode: failure.code);
    } on Failure catch (failure) {
      return ToolOutcome.failure(failure.userMessage, errorCode: 'credentials');
    }
  }
}

/// Moonshot / Kimi 内置联网搜索透传工具（`builtin_function`: `$web_search`）。
///
/// Kimi 发起 `$web_search` 调用后，客户端只需将原始参数 JSON 原样作为
/// `role: "tool", name: "$web_search"` 回传，服务端将在下一轮执行实际搜索并注入结果。
class MoonshotBuiltinWebSearchTool extends Tool {
  const MoonshotBuiltinWebSearchTool();

  static const toolName = r'$web_search';

  @override
  String get name => toolName;

  @override
  String get description => 'Moonshot / Kimi 服务端内置联网搜索透传函数。';

  @override
  String get promptSnippet => '调用 Moonshot 服务端内置搜索获取网页最新信息';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': true,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    effectClass: ToolEffectClass.readOnly,
    definitionRevision: definitionDigest([name, description, inputSchema]),
  );

  @override
  Set<String> get requiredCapabilities => const {'network'};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final query = _extractQuerySummary(arguments);
    return query == null ? '服务端原生搜索' : '原生搜索：$query';
  }

  static String? _extractQuerySummary(Map<String, dynamic> arguments) {
    final query = arguments['query'];
    if (query is String && query.trim().isNotEmpty) return query.trim();
    final queries = arguments['queries'];
    if (queries is List) {
      final list = queries
          .whereType<String>()
          .map((q) => q.trim())
          .where((q) => q.isNotEmpty)
          .toList();
      if (list.isNotEmpty) return list.join('；');
    }
    return null;
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    onProgress?.call('已提交至服务端执行搜索');
    return ToolOutcome.success(jsonEncode(arguments));
  }
}
