import 'dart:convert';

import '../../../data/models/tool_call_record.dart';
import '../skills/skill_package.dart';
import 'mcp_tool_presentation.dart';

/// 扩展管理工具（Skill 与 MCP 代理/管理）的语义标签、摘要与展示视图模型。
///
/// 输入：单条 [ToolCallRecord]（含调用参数、执行回执与生命周期状态）。
/// 输出：收起行标题/详情/右侧摘要、纯文本回执投影，以及 Skill 类卡片所需的结构化数据；
/// 副作用：无。

const extensionToolNames = <String>{
  'read_skill',
  'manage_skill',
  'manage_mcp',
  'tool_search',
  'mcp_search',
  'mcp_call',
  'mcp_resource',
  'mcp_prompt',
};

bool isExtensionTool(String toolName) => extensionToolNames.contains(toolName);

/// Skill 管理动作的简短中文标牌（供流式扫描器与展开卡片共用）。
String manageSkillActionShortLabel(String action) => switch (action) {
  'list' => '列出',
  'create' => '新建',
  'update' => '更新',
  'delete' => '删除',
  'set_enabled' => '启停',
  'import_dir' => '目录导入',
  'import_github' => 'GitHub 导入',
  _ => action,
};

/// MCP 管理动作的简短中文标牌（供流式扫描器与展开卡片共用）。
String manageMcpActionShortLabel(String action) => switch (action) {
  'list' => '列出',
  'add' => '添加',
  'update' => '更新',
  'test' => '测试连接',
  'set_enabled' => '启停',
  'remove' => '移除',
  'import_json' => '导入配置',
  'request_secrets' => '配置凭据',
  _ => action,
};

/// 按操作语义返回中文标题（用于卡片标题、确认底板抬头与执行记录）。
String? extensionToolRecordLabel(ToolCallRecord record) {
  final args = record.arguments;
  final action = args['action'] as String? ?? '';
  if (record.toolName == 'manage_skill') {
    return switch (action) {
      'list' => '查看 Skill 列表',
      'create' => '创建 Skill',
      'update' => '更新 Skill',
      'delete' => '删除 Skill',
      'set_enabled' => _isDisableOnly(args) ? '停用 Skill' : '启用 Skill',
      'import_dir' => '从目录导入 Skill',
      'import_github' => '从 GitHub 导入 Skill',
      _ => '管理 Skill',
    };
  }
  if (record.toolName == 'manage_mcp') {
    return switch (action) {
      'list' => '查看 MCP 服务',
      'add' => '添加 MCP 服务',
      'update' => '更新 MCP 服务',
      'test' => '测试 MCP 连接',
      'set_enabled' => _isDisableOnly(args) ? '停用 MCP 服务' : '启用 MCP 服务',
      'remove' => '移除 MCP 服务',
      'import_json' => '导入 MCP 配置',
      'request_secrets' => '配置 MCP 凭据',
      _ => '管理 MCP',
    };
  }
  if (record.toolName == 'tool_search') {
    final exactTool = stringOrNull(args['tool']);
    return exactTool != null ? '查看工具定义' : '发现工具';
  }
  if (record.toolName == 'mcp_resource') {
    return action == 'read' ? '读取 MCP 资源' : '查看 MCP 资源';
  }
  if (record.toolName == 'mcp_prompt') {
    return action == 'get' ? '获取 MCP 提示词' : '查看 MCP 提示词';
  }
  return null;
}

bool _isDisableOnly(Map<String, dynamic> args) {
  final enables = args['enabled'] == true || args['bindToAssistant'] == true;
  final disables = args['enabled'] == false || args['bindToAssistant'] == false;
  return disables && !enables;
}

/// 收起行中展示在标题右侧的单行精简目标（去除原始英文 action 名）。
String? extensionToolDetail(ToolCallRecord record) {
  final args = record.arguments;
  return switch (record.toolName) {
    'read_skill' => _readSkillDetail(record),
    'manage_skill' => _manageSkillDetail(record),
    'manage_mcp' => manageMcpDetail(record),
    'tool_search' => _toolSearchDetail(args),
    'mcp_search' => _mcpSearchDetail(args),
    'mcp_call' => _mcpCallDetail(args),
    'mcp_resource' => _mcpResourceDetail(args),
    'mcp_prompt' => _mcpPromptDetail(args),
    _ => null,
  };
}

String? _mcpResourceDetail(Map<String, dynamic> args) {
  final server = stringOrNull(args['server']);
  final uri = stringOrNull(args['uri']);
  if (server != null && uri != null) return '$server · $uri';
  return uri ?? server;
}

String? _mcpPromptDetail(Map<String, dynamic> args) {
  final server = stringOrNull(args['server']);
  final name = stringOrNull(args['name']);
  if (server != null && name != null) return '$server · $name';
  return name ?? server;
}

String? _readSkillDetail(ToolCallRecord record) {
  final args = record.arguments;
  final decoded = tryDecodeJsonMap(record.result);
  final name =
      stringOrNull(decoded?['name']) ??
      stringOrNull(args['name']) ??
      stringOrNull(args['skillId']);
  final rel =
      stringOrNull(decoded?['relativePath']) ??
      stringOrNull(args['relativePath']);
  if (name == null) return rel;
  if (rel == null || rel == 'SKILL.md') return name;
  return '$name / $rel';
}

String? _manageSkillDetail(ToolCallRecord record) {
  final args = record.arguments;
  final action = stringOrNull(args['action']) ?? '';
  if (action == 'list') return null;
  if (action == 'import_dir') return stringOrNull(args['path']);
  if (action == 'import_github') {
    final url = stringOrNull(args['url']);
    return url == null ? null : shortenGitHubUrl(url);
  }
  final decoded = tryDecodeJsonMap(record.result);
  final skillMap = mapOrNull(decoded?['skill']);
  final fromResult =
      stringOrNull(skillMap?['name']) ?? stringOrNull(decoded?['deleted']);
  final fromArgs =
      stringOrNull(args['name']) ?? stringOrNull(args['replaceName']);
  if (fromResult != null) return fromResult;
  if (fromArgs != null) return fromArgs;
  final skillMd = stringOrNull(args['skillMd']);
  if (skillMd != null) {
    return _peekSkillName(skillMd);
  }
  return null;
}

String? _toolSearchDetail(Map<String, dynamic> args) {
  final rawTool = stringOrNull(args['tool']);
  final tool = rawTool == null ? null : redactToolDisplayText(rawTool);
  final rawQuery = stringOrNull(args['query']);
  final query = rawQuery == null ? null : redactToolDisplayText(rawQuery);
  final rawServer = stringOrNull(args['server']);
  final server = rawServer == null ? null : redactToolDisplayText(rawServer);
  final category = switch (stringOrNull(args['category'])?.toLowerCase()) {
    'builtin' => '内置工具',
    'mcp' => 'MCP 工具',
    _ => null,
  };
  final target = tool ?? query;
  if (server != null && target != null) return '$server · $target';
  if (category != null && target != null) return '$category · $target';
  return target ?? server ?? category ?? '全部能力';
}

String? _mcpSearchDetail(Map<String, dynamic> args) {
  final rawTool = stringOrNull(args['tool']);
  final tool = rawTool == null ? null : redactToolDisplayText(rawTool);
  final rawQuery = stringOrNull(args['query']);
  final query = rawQuery == null ? null : redactToolDisplayText(rawQuery);
  final rawServer = stringOrNull(args['server']);
  final server = rawServer == null ? null : redactToolDisplayText(rawServer);
  final target = tool ?? query;
  if (server != null && target != null) return '$server · $target';
  return target ?? server ?? '全部工具';
}

String? _mcpCallDetail(Map<String, dynamic> args) {
  final rawServer = stringOrNull(args['server']);
  final server = rawServer == null ? null : redactToolDisplayText(rawServer);
  final rawTool = stringOrNull(args['tool']);
  final tool = rawTool == null ? null : redactToolDisplayText(rawTool);
  if (server != null && tool != null) return '$server · $tool';
  return server ?? tool;
}

/// 精简 GitHub URL 为 `owner/repo[/subpath]`，保持单行可读。
String shortenGitHubUrl(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.host != 'github.com' && uri.host != 'www.github.com')) {
    return trimmed;
  }
  final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segs.length < 2) return trimmed;
  final repo = '${segs[0]}/${segs[1].replaceFirst(RegExp(r'\.git$'), '')}';
  if (segs.length > 4 && (segs[2] == 'tree' || segs[2] == 'blob')) {
    return '$repo/${segs.sublist(4).join('/')}';
  }
  return repo;
}

/// 已完成态收起行右侧的精简结果摘要（对应 DESIGN.md §5）。
String? extensionToolRightSummary(ToolCallRecord record) {
  if (record.status != ToolCallStatus.succeeded) return null;
  final decoded = tryDecodeJsonMap(record.result);
  switch (record.toolName) {
    case 'read_skill':
      final content = decoded?['content'] as String?;
      if (content == null) return null;
      final lines = countTextLines(content);
      final hasMore = decoded?['nextOffset'] != null;
      return hasMore ? '$lines 行 · 未完' : '$lines 行';
    case 'manage_skill':
      return _manageSkillRightSummary(record, decoded);
    case 'manage_mcp':
      return manageMcpRightSummary(record, decoded);
    case 'tool_search':
      final total = decoded?['totalMatches'];
      final activated =
          (decoded?['activatedBuiltInTools'] as List?)?.length ?? 0;
      if (total is num) {
        final hasMore = decoded?['hasMore'] == true;
        final count = total.toInt();
        if (count == 0) return '无匹配';
        if (activated > 0) return '$count 项 · 激活 $activated';
        return hasMore ? '$count 个工具 · 未完' : '$count 个工具';
      }
      return null;
    case 'mcp_search':
      final total = decoded?['totalMatches'];
      if (total is num) {
        final hasMore = decoded?['hasMore'] == true;
        final count = total.toInt();
        if (count == 0) return '无匹配';
        return hasMore ? '$count 个工具 · 未完' : '$count 个工具';
      }
      return null;
    case 'mcp_call':
      return null;
    case 'mcp_resource':
      final action =
          stringOrNull(decoded?['action']) ??
          stringOrNull(record.arguments['action']);
      if (action == 'list') {
        final resCount = (decoded?['resources'] as List?)?.length ?? 0;
        final tplCount = (decoded?['templates'] as List?)?.length ?? 0;
        final total = resCount + tplCount;
        return total == 0 ? '暂无资源' : '$total 项资源';
      }
      final contents = decoded?['contents'] as List?;
      if (contents == null || contents.isEmpty) return '已读取';
      final firstText = contents
          .whereType<Map<String, dynamic>>()
          .map((e) => e['text'])
          .whereType<String>()
          .join('\n');
      return firstText.isEmpty
          ? '${contents.length} 项内容'
          : '${countTextLines(firstText)} 行';
    case 'mcp_prompt':
      final action =
          stringOrNull(decoded?['action']) ??
          stringOrNull(record.arguments['action']);
      if (action == 'list') {
        final count = (decoded?['prompts'] as List?)?.length ?? 0;
        return count == 0 ? '暂无提示词' : '$count 个提示词';
      }
      final messages = decoded?['messages'] as List?;
      return messages == null || messages.isEmpty
          ? '已获取'
          : '${messages.length} 条消息';
  }
  return null;
}

String? _manageSkillRightSummary(
  ToolCallRecord record,
  Map<String, dynamic>? decoded,
) {
  final action =
      stringOrNull(decoded?['action']) ??
      stringOrNull(record.arguments['action']);
  if (action == 'list') {
    final count = decoded?['count'];
    if (count is num) {
      return count.toInt() == 0 ? '暂无 Skill' : '${count.toInt()} 个 Skill';
    }
    return null;
  }
  if (action == 'create') return '已创建';
  if (action == 'update') return '已更新';
  if (action == 'delete') return '已删除';
  if (action == 'import_dir' || action == 'import_github') return '已导入';
  if (action == 'set_enabled') {
    final skill = mapOrNull(decoded?['skill']);
    final enabled = skill?['enabled'] as bool?;
    final bound = skill?['boundToAssistant'] as bool?;
    if (enabled == false) return '已停用';
    if (bound == false) return '已解绑';
    if (enabled == true || bound == true) return '已启用';
    return '已更新';
  }
  return null;
}

/// 将扩展工具的 JSON 回执转为可读纯文本（供复制与兜底文本展示，禁止原样倾倒 JSON）。
String? presentExtensionToolOutput(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  switch (record.toolName) {
    case 'read_skill':
      final content = decoded['content'];
      if (content is! String) return null;
      final nextOffset = decoded['nextOffset'];
      final offset = decoded['offset'];
      final text = content.isEmpty ? '（空内容）' : content;
      if (nextOffset is num) {
        return '$text\n\n[已读位置：${offset ?? 0} → ${nextOffset.toInt()}，还有后续内容]';
      }
      return text;
    case 'manage_skill':
      return _presentManageSkillText(record, decoded);
    case 'manage_mcp':
      return presentManageMcpText(record, decoded);
    case 'tool_search':
      return presentMcpSearchText(decoded, unified: true);
    case 'mcp_search':
      return presentMcpSearchText(decoded);
    case 'mcp_resource':
      return _presentMcpResourceText(decoded);
    case 'mcp_prompt':
      return _presentMcpPromptText(decoded);
  }
  return null;
}

String _presentMcpResourceText(Map<String, dynamic> decoded) {
  final action = stringOrNull(decoded['action']) ?? 'list';
  if (action == 'list') {
    final resources = (decoded['resources'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    final templates = (decoded['templates'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    final lines = <String>[
      for (final item in resources)
        '${item['server'] ?? ''} · ${item['name'] ?? item['uri']} (${item['uri']})',
      for (final tpl in templates)
        '${tpl['server'] ?? ''} · [模板] ${tpl['name'] ?? tpl['uriTemplate']} (${tpl['uriTemplate']})',
    ];
    return lines.isEmpty ? '暂无可用 MCP 资源' : lines.join('\n');
  }
  final contents = (decoded['contents'] as List? ?? const [])
      .whereType<Map<String, dynamic>>();
  final parts = <String>[
    for (final item in contents)
      if (item['text'] is String)
        item['text'] as String
      else if (item['binaryBytes'] is num)
        '二进制资源（${item['uri'] ?? ''}，${item['binaryBytes']} B）',
  ];
  return parts.isEmpty ? '（资源内容为空）' : parts.join('\n\n');
}

String _presentMcpPromptText(Map<String, dynamic> decoded) {
  final action = stringOrNull(decoded['action']) ?? 'list';
  if (action == 'list') {
    final prompts = (decoded['prompts'] as List? ?? const [])
        .whereType<Map<String, dynamic>>();
    final lines = <String>[
      for (final item in prompts)
        '${item['server'] ?? ''} · ${item['name']}${item['description'] != null ? '：${item['description']}' : ''}',
    ];
    return lines.isEmpty ? '暂无可用 MCP 提示词' : lines.join('\n');
  }
  final messages = (decoded['messages'] as List? ?? const [])
      .whereType<Map<String, dynamic>>();
  final parts = <String>[
    for (final msg in messages)
      if (msg['text'] is String && (msg['text'] as String).trim().isNotEmpty)
        (msg['text'] as String).trim(),
  ];
  return parts.isEmpty ? '（提示词无内容）' : parts.join('\n\n');
}

String _presentManageSkillText(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  final data = ManageSkillViewData.fromRecord(record);
  if (data.action == 'list') {
    if (data.items.isEmpty) return '暂无已安装 Skill';
    return [
      for (final item in data.items)
        '${item.name}（${item.statusLabel}）${item.description.isEmpty ? '' : '：${item.description}'}',
    ].join('\n');
  }
  if (data.action == 'delete') {
    final target = data.deletedName ?? data.skill?.name ?? '';
    return target.isEmpty ? '已删除 Skill' : '已删除 Skill「$target」';
  }
  final skill = data.skill;
  if (skill == null) return '${data.badgeLabel}已完成';
  return [
    '${data.badgeLabel} Skill「${skill.name}」（${skill.statusLabel}）',
    if (skill.guestPath.isNotEmpty) '路径：${skill.guestPath}',
    if (skill.description.isNotEmpty) skill.description,
  ].join('\n');
}

/// `read_skill` 卡片展示数据。
class ReadSkillViewData {
  const ReadSkillViewData({
    required this.skillName,
    required this.relativePath,
    required this.content,
    required this.offset,
    required this.lineCount,
    this.guestPath,
    this.nextOffset,
    this.files = const [],
  });

  final String skillName;
  final String relativePath;
  final String content;
  final int offset;
  final int lineCount;
  final String? guestPath;
  final int? nextOffset;
  final List<String> files;

  bool get hasMore => nextOffset != null;

  List<String> get extraFiles =>
      files.where((f) => f != 'SKILL.md' && f != relativePath).toList();

  static ReadSkillViewData? fromRecord(ToolCallRecord record) {
    final decoded = tryDecodeJsonMap(record.result);
    if (decoded == null || decoded['content'] is! String) return null;
    final content = decoded['content'] as String;
    final args = record.arguments;
    final name =
        stringOrNull(decoded['name']) ??
        stringOrNull(args['name']) ??
        stringOrNull(args['skillId']) ??
        'Skill';
    final rel =
        stringOrNull(decoded['relativePath']) ??
        stringOrNull(args['relativePath']) ??
        'SKILL.md';
    return ReadSkillViewData(
      skillName: name,
      relativePath: rel,
      content: content,
      offset: (decoded['offset'] as num?)?.toInt() ?? 0,
      nextOffset: (decoded['nextOffset'] as num?)?.toInt(),
      lineCount: countTextLines(content),
      guestPath: stringOrNull(decoded['path']),
      files: stringListFrom(decoded['files']),
    );
  }
}

/// 单个 Skill 条目的展示投影。
class SkillSummaryViewItem {
  const SkillSummaryViewItem({
    required this.name,
    required this.slug,
    required this.description,
    required this.guestPath,
    required this.enabled,
    required this.boundToAssistant,
    this.source,
    this.files = const [],
  });

  final String name;
  final String slug;
  final String description;
  final String guestPath;
  final bool enabled;
  final bool boundToAssistant;
  final String? source;
  final List<String> files;

  String get statusLabel {
    if (!enabled) return '已停用';
    return boundToAssistant ? '已启用' : '未绑定';
  }

  List<String> get auxiliaryFiles =>
      files.where((f) => f != 'SKILL.md').toList();

  static SkillSummaryViewItem fromMap(Map<String, dynamic> map) {
    final name = stringOrNull(map['name']) ?? stringOrNull(map['slug']) ?? '';
    final slug = stringOrNull(map['slug']) ?? '';
    return SkillSummaryViewItem(
      name: name,
      slug: slug,
      description: stringOrNull(map['description']) ?? '',
      guestPath:
          stringOrNull(map['path']) ?? (slug.isEmpty ? '' : '/skills/$slug'),
      source: stringOrNull(map['source']),
      enabled: map['enabled'] as bool? ?? true,
      boundToAssistant: map['boundToAssistant'] as bool? ?? false,
      files: stringListFrom(map['files']),
    );
  }
}

/// `manage_skill` 辅助文件改动预览项。
class SkillFileChangeViewItem {
  const SkillFileChangeViewItem({required this.path, required this.removed});

  final String path;
  final bool removed;
}

/// `manage_skill` 卡片的统一视图模型（兼容完成态、待确认态与执行中态）。
class ManageSkillViewData {
  const ManageSkillViewData({
    required this.action,
    required this.badgeLabel,
    required this.isDestructive,
    required this.hasResult,
    this.skillsRoot = '/skills',
    this.items = const [],
    this.skill,
    this.previewMarkdown,
    this.fileChanges = const [],
    this.importSource,
    this.replaceName,
    this.desiredEnabled,
    this.desiredBind,
    this.deletedName,
    this.deletedSlug,
  });

  final String action;
  final String badgeLabel;
  final bool isDestructive;
  final bool hasResult;
  final String skillsRoot;
  final List<SkillSummaryViewItem> items;
  final SkillSummaryViewItem? skill;
  final String? previewMarkdown;
  final List<SkillFileChangeViewItem> fileChanges;
  final String? importSource;
  final String? replaceName;
  final bool? desiredEnabled;
  final bool? desiredBind;
  final String? deletedName;
  final String? deletedSlug;

  factory ManageSkillViewData.fromRecord(ToolCallRecord record) {
    final args = record.arguments;
    final decoded = tryDecodeJsonMap(record.result);
    final action =
        stringOrNull(decoded?['action']) ??
        stringOrNull(args['action']) ??
        (decoded?.containsKey('skills') == true ? 'list' : '');
    final hasResult = decoded != null;

    final rawSkills = decoded?['skills'];
    final items = <SkillSummaryViewItem>[
      if (rawSkills is List)
        for (final raw in rawSkills)
          if (raw is Map)
            SkillSummaryViewItem.fromMap(Map<String, dynamic>.from(raw)),
    ];

    final skillMap = mapOrNull(decoded?['skill']);
    SkillSummaryViewItem? skill = skillMap == null
        ? null
        : SkillSummaryViewItem.fromMap(skillMap);

    final rawSkillMd = stringOrNull(args['skillMd']);
    final rawBody = args['body'] is String ? (args['body'] as String) : null;
    ParsedSkillFrontmatter? parsedFrontmatter;
    if (rawSkillMd != null) {
      try {
        parsedFrontmatter = parseSkillFrontmatter(rawSkillMd);
      } on Object {
        parsedFrontmatter = null;
      }
    }

    if (skill == null && action != 'list') {
      final fallbackName =
          stringOrNull(args['name']) ??
          parsedFrontmatter?.name ??
          stringOrNull(args['replaceName']) ??
          '';
      final fallbackDesc =
          stringOrNull(args['skillDescription']) ??
          parsedFrontmatter?.description ??
          '';
      if (fallbackName.isNotEmpty || fallbackDesc.isNotEmpty) {
        skill = SkillSummaryViewItem(
          name: fallbackName,
          slug: '',
          description: fallbackDesc,
          guestPath: '',
          enabled: args['enabled'] as bool? ?? true,
          boundToAssistant: args['bindToAssistant'] as bool? ?? true,
        );
      }
    }

    final previewMarkdown = switch ((rawBody, rawSkillMd, parsedFrontmatter)) {
      (final String body, _, _) when body.trim().isNotEmpty => body.trimRight(),
      (_, _, final ParsedSkillFrontmatter fm) when fm.body.trim().isNotEmpty =>
        fm.body.trimRight(),
      (_, final String md, _) when md.trim().isNotEmpty => md.trimRight(),
      _ => null,
    };

    final fileChanges = _extractFileChanges(args['files']);
    final importSource = switch (action) {
      'import_dir' => stringOrNull(args['path']),
      'import_github' => stringOrNull(args['url']),
      _ => null,
    };

    return ManageSkillViewData(
      action: action,
      badgeLabel: manageSkillActionShortLabel(action),
      isDestructive: action == 'delete',
      hasResult: hasResult,
      skillsRoot: stringOrNull(decoded?['skillsRoot']) ?? '/skills',
      items: items,
      skill: skill,
      previewMarkdown: previewMarkdown,
      fileChanges: fileChanges,
      importSource: importSource,
      replaceName: stringOrNull(args['replaceName']),
      desiredEnabled: args['enabled'] as bool?,
      desiredBind: args['bindToAssistant'] as bool?,
      deletedName: stringOrNull(decoded?['deleted']),
      deletedSlug: stringOrNull(decoded?['slug']),
    );
  }
}

List<SkillFileChangeViewItem> _extractFileChanges(Object? raw) {
  final result = <SkillFileChangeViewItem>[];
  if (raw is List) {
    for (final item in raw) {
      if (item is Map && item['path'] is String) {
        final path = (item['path'] as String).trim();
        if (path.isNotEmpty) {
          result.add(
            SkillFileChangeViewItem(
              path: path,
              removed: item['content'] == null,
            ),
          );
        }
      }
    }
  } else if (raw is Map) {
    for (final entry in raw.entries) {
      final path = entry.key.toString().trim();
      if (path.isNotEmpty) {
        result.add(
          SkillFileChangeViewItem(path: path, removed: entry.value == null),
        );
      }
    }
  }
  return result;
}

String? _peekSkillName(String skillMd) {
  try {
    final parsed = parseSkillFrontmatter(skillMd);
    return parsed.name.trim().isEmpty ? null : parsed.name.trim();
  } on Object {
    return null;
  }
}

/// 以下为跨扩展展示模块共用的安全解析小工具。
Map<String, dynamic>? tryDecodeJsonMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } on FormatException {
    return null;
  }
  return null;
}

Map<String, dynamic>? mapOrNull(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return null;
}

String? stringOrNull(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

List<String> stringListFrom(Object? raw) {
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
}

int countTextLines(String text) {
  if (text.isEmpty) return 0;
  return '\n'.allMatches(text.trimRight()).length + 1;
}
