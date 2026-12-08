import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../tools/tool.dart';
import 'mcp_client.dart';
import 'mcp_runtime.dart';

/// 读取已启用 MCP 服务暴露的只读资源目录或指定 URI 内容。
class McpResourceTool extends Tool {
  McpResourceTool(this._runtime);

  final McpRunRuntime? _runtime;

  @override
  String get name => 'mcp_resource';

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  String get description => '浏览已启用 MCP 服务的只读资源目录（list）或读取指定资源 URI 的内容（read）。';

  @override
  String get promptSnippet => '列出或读取 MCP 服务暴露的只读资源';

  @override
  List<String> get promptGuidelines => const [
    '先用 action="list" 查看可用资源 URI 与模板，再用 action="read" 传入 server 与 uri 读取内容。',
  ];

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'action': {
        'type': 'string',
        'enum': ['list', 'read'],
        'description': '操作类型：list 列出资源与模板；read 读取指定资源 URI',
      },
      'server': {
        'type': 'string',
        'description': 'MCP 服务名称或 ID（list 可选，read 必填）',
      },
      'uri': {'type': 'string', 'description': '要读取的资源 URI（read 必填）'},
    },
    'required': ['action'],
    'additionalProperties': false,
  };

  @override
  ToolSource get source => const ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: 'mcp_resource',
    definitionRevision: 'builtIn:mcp_resource:v1',
    effectClass: ToolEffectClass.readOnly,
  );

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String? ?? 'list';
    final server = arguments['server'] as String?;
    final uri = arguments['uri'] as String?;
    if (action == 'read') {
      return [
        if (server != null && server.isNotEmpty) server,
        ?uri,
      ].join(' · ');
    }
    return server != null && server.isNotEmpty ? '列出 $server 的资源' : '列出 MCP 资源';
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final action = arguments['action'];
    if (action != 'list' && action != 'read') {
      return 'action 必须为 list 或 read';
    }
    if (action == 'read') {
      final server = arguments['server'];
      final uri = arguments['uri'];
      if (server is! String || server.trim().isEmpty) {
        return 'read 操作需要提供 server';
      }
      if (uri is! String || uri.trim().isEmpty) {
        return 'read 操作需要提供 uri';
      }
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
    final runtime = _runtime;
    if (runtime == null) {
      return const ToolOutcome.failure(
        '当前未启用 MCP 服务',
        errorCode: 'mcpUnavailable',
      );
    }
    final action = arguments['action'] as String? ?? 'list';
    final serverFilter = (arguments['server'] as String?)?.trim();
    if (action == 'list') {
      final resources = <Map<String, dynamic>>[];
      final templates = <Map<String, dynamic>>[];
      for (final entry in runtime.activeEntries) {
        if (serverFilter != null &&
            serverFilter.isNotEmpty &&
            entry.profile.id.toLowerCase() != serverFilter.toLowerCase() &&
            entry.profile.name.toLowerCase() != serverFilter.toLowerCase()) {
          continue;
        }
        for (final item in entry.resources) {
          resources.add({
            'server': entry.profile.name,
            'uri': item.uri,
            'name': item.displayName,
            if (item.mimeType != null) 'mimeType': item.mimeType,
            if (item.description != null) 'description': item.description,
          });
        }
        for (final tpl in entry.resourceTemplates) {
          templates.add({
            'server': entry.profile.name,
            'uriTemplate': tpl.uriTemplate,
            'name': tpl.displayName,
            if (tpl.mimeType != null) 'mimeType': tpl.mimeType,
            if (tpl.description != null) 'description': tpl.description,
          });
        }
      }
      return ToolOutcome.success(
        jsonEncode({
          'action': 'list',
          if (serverFilter != null && serverFilter.isNotEmpty)
            'server': serverFilter,
          'resources': resources,
          'templates': templates,
        }),
      );
    }

    final uri = (arguments['uri'] as String).trim();
    try {
      final contents = await runtime.readResource(
        serverFilter!,
        uri,
        cancellation,
        context,
      );
      cancellation.throwIfCancelled();
      final artifacts = <String>[];
      final rendered = <Map<String, dynamic>>[];
      for (final item in contents) {
        if (item.text != null) {
          var text = item.text!;
          final bytes = utf8.encode(text);
          if (bytes.length > McpLimits.previewBytes) {
            final artifact = await context.storage.registerBytes(
              conversationId: context.conversationId,
              name:
                  'mcp-resource-${context.toolCallId}-${artifacts.length}.txt',
              mimeType: item.mimeType ?? 'text/plain',
              bytes: bytes,
            );
            artifacts.add(artifact.id);
            var end = McpLimits.previewBytes;
            while (end > 0 && bytes[end] & 0xc0 == 0x80) {
              end--;
            }
            text =
                '${utf8.decode(bytes.sublist(0, end))}\n\n[完整内容已保存至附件 ${artifact.id}]';
          }
          rendered.add({
            'uri': item.uri,
            if (item.mimeType != null) 'mimeType': item.mimeType,
            'text': text,
          });
        } else if (item.blobBase64 != null) {
          final bytes = base64Decode(item.blobBase64!);
          final artifact = await context.storage.registerBytes(
            conversationId: context.conversationId,
            name: 'mcp-resource-${context.toolCallId}-${artifacts.length}.bin',
            mimeType: item.mimeType ?? 'application/octet-stream',
            bytes: bytes,
          );
          artifacts.add(artifact.id);
          rendered.add({
            'uri': item.uri,
            if (item.mimeType != null) 'mimeType': item.mimeType,
            'binaryBytes': bytes.length,
            'artifactId': artifact.id,
          });
        }
      }
      return ToolOutcome(
        ok: true,
        content: jsonEncode({
          'action': 'read',
          'server':
              runtime.resolveServer(serverFilter)?.profile.name ?? serverFilter,
          'uri': uri,
          'contents': rendered,
        }),
        artifacts: artifacts,
      );
    } on ToolCancelled {
      return const ToolOutcome.cancelled('已取消读取 MCP 资源');
    } on Failure catch (failure) {
      return ToolOutcome.failure(
        failure.userMessage,
        errorCode: failure is McpFailure ? failure.code : 'mcpResourceError',
      );
    }
  }
}

/// 浏览或获取已启用 MCP 服务暴露的提示词模板。
class McpPromptTool extends Tool {
  McpPromptTool(this._runtime);

  final McpRunRuntime? _runtime;

  @override
  String get name => 'mcp_prompt';

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  String get description => '列出已启用 MCP 服务的提示词模板（list）或按参数获取渲染后的提示词内容（get）。';

  @override
  String get promptSnippet => '列出或获取 MCP 服务的提示词模板';

  @override
  List<String> get promptGuidelines => const [
    '先用 action="list" 查看可用提示词与参数要求，再用 action="get" 传入 server、name 与 arguments 获取模板内容。',
  ];

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'action': {
        'type': 'string',
        'enum': ['list', 'get'],
        'description': '操作类型：list 列出提示词模板；get 渲染指定提示词',
      },
      'server': {
        'type': 'string',
        'description': 'MCP 服务名称或 ID（list 可选，get 必填）',
      },
      'name': {'type': 'string', 'description': '提示词模板名称（get 必填）'},
      'arguments': {
        'type': 'object',
        'additionalProperties': {'type': 'string'},
        'description': '提示词模板参数键值映射（可选）',
      },
    },
    'required': ['action'],
    'additionalProperties': false,
  };

  @override
  ToolSource get source => const ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: 'mcp_prompt',
    definitionRevision: 'builtIn:mcp_prompt:v1',
    effectClass: ToolEffectClass.readOnly,
  );

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String? ?? 'list';
    final server = arguments['server'] as String?;
    final promptName = arguments['name'] as String?;
    if (action == 'get') {
      return [
        if (server != null && server.isNotEmpty) server,
        if (promptName != null && promptName.isNotEmpty) promptName,
      ].join(' · ');
    }
    return server != null && server.isNotEmpty
        ? '列出 $server 的提示词'
        : '列出 MCP 提示词';
  }

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final action = arguments['action'];
    if (action != 'list' && action != 'get') {
      return 'action 必须为 list 或 get';
    }
    if (action == 'get') {
      final server = arguments['server'];
      final promptName = arguments['name'];
      if (server is! String || server.trim().isEmpty) {
        return 'get 操作需要提供 server';
      }
      if (promptName is! String || promptName.trim().isEmpty) {
        return 'get 操作需要提供 name';
      }
    }
    final rawArgs = arguments['arguments'];
    if (rawArgs != null && rawArgs is! Map) {
      return 'arguments 必须是字符串键值对象';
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
    final runtime = _runtime;
    if (runtime == null) {
      return const ToolOutcome.failure(
        '当前未启用 MCP 服务',
        errorCode: 'mcpUnavailable',
      );
    }
    final action = arguments['action'] as String? ?? 'list';
    final serverFilter = (arguments['server'] as String?)?.trim();
    if (action == 'list') {
      final prompts = <Map<String, dynamic>>[];
      for (final entry in runtime.activeEntries) {
        if (serverFilter != null &&
            serverFilter.isNotEmpty &&
            entry.profile.id.toLowerCase() != serverFilter.toLowerCase() &&
            entry.profile.name.toLowerCase() != serverFilter.toLowerCase()) {
          continue;
        }
        for (final prompt in entry.prompts) {
          prompts.add({
            'server': entry.profile.name,
            'name': prompt.name,
            if (prompt.title != null) 'title': prompt.title,
            if (prompt.description != null) 'description': prompt.description,
            'arguments': [for (final arg in prompt.arguments) arg.toJson()],
          });
        }
      }
      return ToolOutcome.success(
        jsonEncode({
          'action': 'list',
          if (serverFilter != null && serverFilter.isNotEmpty)
            'server': serverFilter,
          'prompts': prompts,
        }),
      );
    }

    final promptName = (arguments['name'] as String).trim();
    final rawArgs = arguments['arguments'] as Map? ?? const {};
    final stringArgs = <String, String>{
      for (final entry in rawArgs.entries)
        entry.key.toString(): entry.value?.toString() ?? '',
    };
    try {
      final result = await runtime.getPrompt(
        serverFilter!,
        promptName,
        stringArgs,
        cancellation,
        context,
      );
      cancellation.throwIfCancelled();
      return ToolOutcome.success(
        jsonEncode({
          'action': 'get',
          'server':
              runtime.resolveServer(serverFilter)?.profile.name ?? serverFilter,
          'name': promptName,
          if (result.description != null) 'description': result.description,
          'messages': [for (final msg in result.messages) msg.toJson()],
        }),
      );
    } on ToolCancelled {
      return const ToolOutcome.cancelled('已取消获取 MCP 提示词');
    } on Failure catch (failure) {
      return ToolOutcome.failure(
        failure.userMessage,
        errorCode: failure is McpFailure ? failure.code : 'mcpPromptError',
      );
    }
  }
}
