import 'package:flutter/foundation.dart';

import 'tool_source.dart';

/// MCP 服务端在 `initialize` 响应中声明的能力集合。
@immutable
class McpServerCapabilities {
  const McpServerCapabilities({
    this.tools = false,
    this.toolsListChanged = false,
    this.resources = false,
    this.resourcesSubscribe = false,
    this.resourcesListChanged = false,
    this.prompts = false,
    this.promptsListChanged = false,
  });

  final bool tools;
  final bool toolsListChanged;
  final bool resources;
  final bool resourcesSubscribe;
  final bool resourcesListChanged;
  final bool prompts;
  final bool promptsListChanged;

  bool get hasAnyCapability => tools || resources || prompts;

  bool get wantsServerEvents =>
      toolsListChanged || resourcesListChanged || promptsListChanged;

  factory McpServerCapabilities.fromInitializeCapabilities(Object? raw) {
    if (raw is! Map) return const McpServerCapabilities();
    final toolsRaw = raw['tools'];
    final resourcesRaw = raw['resources'];
    final promptsRaw = raw['prompts'];
    return McpServerCapabilities(
      tools: toolsRaw is Map,
      toolsListChanged: toolsRaw is Map && toolsRaw['listChanged'] == true,
      resources: resourcesRaw is Map,
      resourcesSubscribe:
          resourcesRaw is Map && resourcesRaw['subscribe'] == true,
      resourcesListChanged:
          resourcesRaw is Map && resourcesRaw['listChanged'] == true,
      prompts: promptsRaw is Map,
      promptsListChanged:
          promptsRaw is Map && promptsRaw['listChanged'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
    'tools': tools,
    'toolsListChanged': toolsListChanged,
    'resources': resources,
    'resourcesSubscribe': resourcesSubscribe,
    'resourcesListChanged': resourcesListChanged,
    'prompts': prompts,
    'promptsListChanged': promptsListChanged,
  };

  factory McpServerCapabilities.fromJson(Map<String, dynamic> json) =>
      McpServerCapabilities(
        tools: json['tools'] == true,
        toolsListChanged: json['toolsListChanged'] == true,
        resources: json['resources'] == true,
        resourcesSubscribe: json['resourcesSubscribe'] == true,
        resourcesListChanged: json['resourcesListChanged'] == true,
        prompts: json['prompts'] == true,
        promptsListChanged: json['promptsListChanged'] == true,
      );
}

/// MCP 服务端暴露的只读资源条目（`resources/list`）。
@immutable
class McpResource {
  const McpResource({
    required this.uri,
    required this.name,
    this.title,
    this.description,
    this.mimeType,
    this.size,
  });

  final String uri;
  final String name;
  final String? title;
  final String? description;
  final String? mimeType;
  final int? size;

  String get displayName =>
      (title != null && title!.trim().isNotEmpty) ? title!.trim() : name;

  Map<String, dynamic> toJson() => {
    'uri': uri,
    'name': name,
    if (title != null) 'title': title,
    if (description != null) 'description': description,
    if (mimeType != null) 'mimeType': mimeType,
    if (size != null) 'size': size,
  };

  factory McpResource.fromJson(Map<String, dynamic> json) => McpResource(
    uri: json['uri'] as String? ?? '',
    name: json['name'] as String? ?? (json['uri'] as String? ?? ''),
    title: json['title'] as String?,
    description: json['description'] as String?,
    mimeType: json['mimeType'] as String?,
    size: (json['size'] as num?)?.toInt(),
  );
}

/// MCP 服务端暴露的资源 URI 模板（`resources/templates/list`）。
@immutable
class McpResourceTemplate {
  const McpResourceTemplate({
    required this.uriTemplate,
    required this.name,
    this.title,
    this.description,
    this.mimeType,
  });

  final String uriTemplate;
  final String name;
  final String? title;
  final String? description;
  final String? mimeType;

  String get displayName =>
      (title != null && title!.trim().isNotEmpty) ? title!.trim() : name;

  Map<String, dynamic> toJson() => {
    'uriTemplate': uriTemplate,
    'name': name,
    if (title != null) 'title': title,
    if (description != null) 'description': description,
    if (mimeType != null) 'mimeType': mimeType,
  };

  factory McpResourceTemplate.fromJson(Map<String, dynamic> json) =>
      McpResourceTemplate(
        uriTemplate: json['uriTemplate'] as String? ?? '',
        name: json['name'] as String? ?? (json['uriTemplate'] as String? ?? ''),
        title: json['title'] as String?,
        description: json['description'] as String?,
        mimeType: json['mimeType'] as String?,
      );
}

/// `resources/read` 返回的单个资源内容块。
@immutable
class McpResourceContent {
  const McpResourceContent({
    required this.uri,
    this.mimeType,
    this.text,
    this.blobBase64,
  });

  final String uri;
  final String? mimeType;
  final String? text;
  final String? blobBase64;

  bool get isBinary => blobBase64 != null && blobBase64!.isNotEmpty;

  Map<String, dynamic> toJson() => {
    'uri': uri,
    if (mimeType != null) 'mimeType': mimeType,
    if (text != null) 'text': text,
    if (blobBase64 != null) 'blob': blobBase64,
  };

  factory McpResourceContent.fromJson(Map<String, dynamic> json) =>
      McpResourceContent(
        uri: json['uri'] as String? ?? '',
        mimeType: json['mimeType'] as String?,
        text: json['text'] as String?,
        blobBase64: json['blob'] as String?,
      );
}

/// MCP Prompt 模板参数定义。
@immutable
class McpPromptArgument {
  const McpPromptArgument({
    required this.name,
    this.description,
    this.required = false,
  });

  final String name;
  final String? description;
  final bool required;

  Map<String, dynamic> toJson() => {
    'name': name,
    if (description != null) 'description': description,
    'required': required,
  };

  factory McpPromptArgument.fromJson(Map<String, dynamic> json) =>
      McpPromptArgument(
        name: json['name'] as String? ?? '',
        description: json['description'] as String?,
        required: json['required'] == true,
      );
}

/// MCP 服务端暴露的提示词模板（`prompts/list`）。
@immutable
class McpPrompt {
  const McpPrompt({
    required this.name,
    this.title,
    this.description,
    this.arguments = const [],
  });

  final String name;
  final String? title;
  final String? description;
  final List<McpPromptArgument> arguments;

  String get displayName =>
      (title != null && title!.trim().isNotEmpty) ? title!.trim() : name;

  Map<String, dynamic> toJson() => {
    'name': name,
    if (title != null) 'title': title,
    if (description != null) 'description': description,
    'arguments': [for (final arg in arguments) arg.toJson()],
  };

  factory McpPrompt.fromJson(Map<String, dynamic> json) => McpPrompt(
    name: json['name'] as String? ?? '',
    title: json['title'] as String?,
    description: json['description'] as String?,
    arguments: List.unmodifiable([
      for (final raw in (json['arguments'] as List? ?? const []))
        if (raw is Map<String, dynamic>) McpPromptArgument.fromJson(raw),
    ]),
  );
}

/// `prompts/get` 返回的单条消息。
@immutable
class McpPromptMessage {
  const McpPromptMessage({
    required this.role,
    required this.text,
    this.mimeType,
    this.resourceUri,
  });

  final String role;
  final String text;
  final String? mimeType;
  final String? resourceUri;

  Map<String, dynamic> toJson() => {
    'role': role,
    'text': text,
    if (mimeType != null) 'mimeType': mimeType,
    if (resourceUri != null) 'resourceUri': resourceUri,
  };

  factory McpPromptMessage.fromProtocolJson(Map<String, dynamic> json) {
    final role = json['role'] as String? ?? 'user';
    final content = json['content'];
    if (content is String) {
      return McpPromptMessage(role: role, text: content);
    }
    if (content is Map<String, dynamic>) {
      final type = content['type'] as String? ?? 'text';
      if (type == 'text') {
        return McpPromptMessage(
          role: role,
          text: content['text'] as String? ?? '',
        );
      }
      if (type == 'resource' && content['resource'] is Map<String, dynamic>) {
        final res = content['resource'] as Map<String, dynamic>;
        final uri = res['uri'] as String?;
        final text = res['text'] as String?;
        final mime = res['mimeType'] as String?;
        return McpPromptMessage(
          role: role,
          text: text ?? '[资源：$uri]',
          mimeType: mime,
          resourceUri: uri,
        );
      }
      if (type == 'image') {
        return McpPromptMessage(
          role: role,
          text: '[内嵌图片 (${content['mimeType'] ?? 'image'})]',
          mimeType: content['mimeType'] as String?,
        );
      }
    }
    return McpPromptMessage(role: role, text: '');
  }
}

/// `prompts/get` 渲染结果。
@immutable
class McpPromptResult {
  const McpPromptResult({this.description, this.messages = const []});

  final String? description;
  final List<McpPromptMessage> messages;

  /// 将提示词消息合并为可直接插入聊天输入框的纯文本。
  String renderForInput() {
    if (messages.isEmpty) return description ?? '';
    if (messages.length == 1) return messages.first.text.trim();
    return messages
        .where((m) => m.text.trim().isNotEmpty)
        .map(
          (m) => m.role == 'user'
              ? m.text.trim()
              : '[${m.role}]\n${m.text.trim()}',
        )
        .join('\n\n');
  }

  Map<String, dynamic> toJson() => {
    if (description != null) 'description': description,
    'messages': [for (final msg in messages) msg.toJson()],
  };
}

/// 连接握手完成后完整发现的 MCP 目录快照。
@immutable
class McpCatalogSnapshot {
  const McpCatalogSnapshot({
    required this.protocolVersion,
    required this.capabilities,
    this.tools = const [],
    this.resources = const [],
    this.resourceTemplates = const [],
    this.prompts = const [],
  });

  final String protocolVersion;
  final McpServerCapabilities capabilities;
  final List<ToolSnapshot> tools;
  final List<McpResource> resources;
  final List<McpResourceTemplate> resourceTemplates;
  final List<McpPrompt> prompts;
}
