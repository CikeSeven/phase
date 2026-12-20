import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import '../tools/tool.dart';
import 'skill_package.dart';

/// AI 自管理 Skill 的内置工具：列出、创建、更新、删除、启停与导入。
class ManageSkillTool extends Tool {
  ManageSkillTool({
    SkillRepository? repository,
    Future<SkillRepository> Function()? loadRepository,
    required this.assistants,
    required this.assistantId,
    this.onMutated,
  }) : assert(repository != null || loadRepository != null),
       _loadRepository = loadRepository ?? (() async => repository!);

  final Future<SkillRepository> Function() _loadRepository;
  final AssistantRepository assistants;
  final String? assistantId;
  final void Function()? onMutated;

  Future<SkillRepository> get _repository => _loadRepository();

  static const toolName = 'manage_skill';

  @override
  String get name => toolName;

  @override
  String get description =>
      '管理相月（Phase）的 Skill：列出全部已安装 Skill、创建或更新 SKILL.md 与辅助文件、'
      '切换启用与当前助手绑定、删除 Skill，或从工作区目录 / GitHub URL 导入。变更后在下一步立即可用。';

  @override
  String get promptSnippet => '管理 Skill（列出、创建、更新、启停、删除、导入）';

  @override
  List<String> get promptGuidelines => const [
    '管理 Skill 使用 manage_skill；新建或更新后默认绑定到当前助手，下一步即可用 read_skill 读取。',
  ];

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'action': {
        'type': 'string',
        'enum': [
          'list',
          'create',
          'update',
          'delete',
          'set_enabled',
          'import_dir',
          'import_github',
        ],
        'description': '操作类型',
      },
      'name': {
        'type': 'string',
        'description': 'Skill 名称或 slug（create/update/delete/set_enabled 必填）',
      },
      'skillDescription': {
        'type': 'string',
        'description': 'Skill 简介（1–1024 字符，用于任务匹配；create 必填，update 可选）',
      },
      'body': {
        'type': 'string',
        'description': 'SKILL.md 正文（不含 frontmatter；与 skillMd 二选一）',
      },
      'skillMd': {
        'type': 'string',
        'description': '完整 SKILL.md 文本（含 YAML frontmatter；与 body 二选一）',
      },
      'files': {
        'type': 'array',
        'description': '可选辅助文件列表（如 references/guide.md、scripts/run.py）；update 时 content 为 null 表示删除该文件',
        'items': {
          'type': 'object',
          'properties': {
            'path': {'type': 'string', 'description': '相对路径'},
            'content': {
              'type': ['string', 'null'],
              'description': '文件内容；传 null 删除对应文件',
            },
          },
          'required': ['path'],
          'additionalProperties': false,
        },
      },
      'enabled': {'type': 'boolean', 'description': '全局启用状态（set_enabled 可选）'},
      'bindToAssistant': {
        'type': 'boolean',
        'description': '是否绑定到当前助手（create/import 默认 true；set_enabled 可选）',
      },
      'path': {
        'type': 'string',
        'description': 'import_dir 的目录路径（支持工作区相对路径或绝对路径）',
      },
      'url': {
        'type': 'string',
        'description': 'import_github 的 GitHub 仓库或子目录 URL',
      },
      'replaceName': {
        'type': 'string',
        'description': 'import_dir / import_github 替换已有 Skill 时的目标名称或 slug',
      },
    },
    'required': ['action'],
    'additionalProperties': false,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: toolName,
    definitionRevision: definitionDigest([name, description, inputSchema]),
    effectClass: ToolEffectClass.unknown,
  );

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String? ?? '';
    final target = (arguments['name'] ?? arguments['replaceName'] ?? '')
        .toString();
    return switch (action) {
      'list' => '列出全部 Skill',
      'create' => '创建 Skill「$target」',
      'update' => '更新 Skill「$target」',
      'delete' => '删除 Skill「$target」',
      'set_enabled' =>
        '${arguments['enabled'] == false || arguments['bindToAssistant'] == false ? '停用' : '启用'} Skill「$target」',
      'import_dir' => '从目录导入 Skill：${arguments['path'] ?? ''}',
      'import_github' => '从 GitHub 导入 Skill：${arguments['url'] ?? ''}',
      _ => '管理 Skill',
    };
  }

  static bool isReadOrDisableOnly(Map<String, dynamic> arguments) {
    final action = arguments['action'] as String?;
    if (action == 'list') return true;
    if (action == 'set_enabled') {
      final enablesGlobal = arguments['enabled'] == true;
      final enablesAssistant = arguments['bindToAssistant'] == true;
      return !enablesGlobal && !enablesAssistant;
    }
    return false;
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    try {
      final action = arguments['action'] as String?;
      return switch (action) {
        'list' => await _list(cancellation),
        'create' => await _create(arguments, cancellation),
        'update' => await _update(arguments, cancellation),
        'delete' => await _delete(arguments, cancellation),
        'set_enabled' => await _setEnabled(arguments, cancellation),
        'import_dir' => await _importDir(arguments, context, cancellation),
        'import_github' => await _importGitHub(arguments, cancellation),
        _ => const ToolOutcome.failure(
          '不支持的 action 参数',
          errorCode: 'invalidArguments',
        ),
      };
    } on ToolCancelled {
      return const ToolOutcome.cancelled('已取消 Skill 管理操作');
    } on Failure catch (error) {
      return ToolOutcome.failure(
        error.userMessage,
        errorCode: error is SkillFailure ? error.code : 'skillFailed',
      );
    }
  }

  Future<ToolOutcome> _list(RunCancellation cancellation) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final before = await repository.list();
    final entries = await repository.syncFromDisk();
    if (_catalogChanged(before, entries)) {
      onMutated?.call();
    }
    final assistant = assistantId == null
        ? null
        : await assistants.getById(assistantId!);
    final bound = assistant?.skillIds ?? const <String>{};
    final hasUnbound =
        assistantId != null && entries.any((item) => !bound.contains(item.id));
    return ToolOutcome.success(
      jsonEncode({
        'skillsRoot': '/skills',
        'count': entries.length,
        'skills': [
          for (final item in entries)
            _summary(item, boundToAssistant: bound.contains(item.id)),
        ],
        if (hasUnbound)
          'hint':
              'boundToAssistant=false 的 Skill 当前未绑定到本助手，无法通过 read_file 或 read_skill 读取；'
              '如需使用，请先调用 manage_skill(action: "set_enabled", name: "<名称>", bindToAssistant: true) 绑定。',
      }),
    );
  }

  Future<ToolOutcome> _create(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final files = _parseFiles(arguments['files']);
    final skillMd = arguments['skillMd'] as String?;
    final SkillInstallation created;
    if (skillMd != null && skillMd.trim().isNotEmpty) {
      created = await repository.importFromMarkdown(
        skillMd,
        extraFiles: files,
        source: 'AI 创建',
      );
    } else {
      final name = (arguments['name'] as String?)?.trim() ?? '';
      final desc =
          ((arguments['skillDescription'] as String?)?.trim() ?? '').isNotEmpty
          ? (arguments['skillDescription'] as String).trim()
          : (arguments['description'] as String?)?.trim() ?? '';
      final body = (arguments['body'] as String?) ?? '';
      if (name.isEmpty || desc.isEmpty) {
        return const ToolOutcome.failure(
          'create 需要提供 name 与 skillDescription（或直接提供完整 skillMd）',
          errorCode: 'invalidArguments',
        );
      }
      created = await repository.createOrUpdate(
        name: name,
        description: desc,
        body: body,
        files: files,
        source: 'AI 创建',
      );
    }
    final bind = arguments['bindToAssistant'] as bool? ?? true;
    if (bind) await _bindAssistant(created.id, true);
    onMutated?.call();
    return ToolOutcome.success(
      jsonEncode({
        'action': 'create',
        'skill': _summary(
          created,
          boundToAssistant: bind && assistantId != null,
        ),
      }),
    );
  }

  Future<ToolOutcome> _update(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final targetName = (arguments['name'] as String?)?.trim() ?? '';
    if (targetName.isEmpty) {
      return const ToolOutcome.failure(
        'update 需要提供已有 Skill 的 name 或 slug',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await repository.findByNameOrId(targetName);
    if (existing == null) {
      return ToolOutcome.failure(
        'Skill「$targetName」不存在，可先调用 action: "list" 查看',
        errorCode: 'missingInstallation',
      );
    }
    final files = _parseFiles(arguments['files']);
    final skillMd = arguments['skillMd'] as String?;
    final SkillInstallation updated;
    if (skillMd != null && skillMd.trim().isNotEmpty) {
      updated = await repository.importFromMarkdown(
        skillMd,
        replaceId: existing.id,
        extraFiles: files,
        source: existing.snapshot.source,
      );
    } else {
      final rawFile = File(p.join(existing.snapshot.installedPath, 'SKILL.md'));
      final currentParsed = await rawFile.exists()
          ? parseSkillFrontmatter(
              await rawFile.readAsString(),
              fallbackName: existing.slug,
            )
          : ParsedSkillFrontmatter(
              name: existing.snapshot.name,
              description: existing.snapshot.description,
              body: '',
            );
      final nextDesc =
          (arguments['skillDescription'] as String?)?.trim().isNotEmpty == true
          ? (arguments['skillDescription'] as String).trim()
          : currentParsed.description;
      final nextBody = arguments.containsKey('body')
          ? (arguments['body'] as String? ?? '')
          : currentParsed.body;
      updated = await repository.createOrUpdate(
        id: existing.id,
        name: existing.snapshot.name,
        description: nextDesc,
        body: nextBody,
        files: files,
        source: existing.snapshot.source,
      );
    }
    if (arguments['bindToAssistant'] case final bool bind) {
      await _bindAssistant(updated.id, bind);
    }
    onMutated?.call();
    final bound = await _isBound(updated.id);
    return ToolOutcome.success(
      jsonEncode({
        'action': 'update',
        'skill': _summary(updated, boundToAssistant: bound),
      }),
    );
  }

  Future<ToolOutcome> _delete(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final targetName = (arguments['name'] as String?)?.trim() ?? '';
    if (targetName.isEmpty) {
      return const ToolOutcome.failure(
        'delete 需要提供 Skill 的 name 或 slug',
        errorCode: 'invalidArguments',
      );
    }
    final existing = await repository.findByNameOrId(targetName);
    if (existing == null) {
      return ToolOutcome.failure(
        'Skill「$targetName」不存在',
        errorCode: 'missingInstallation',
      );
    }
    await repository.delete(existing.id);
    onMutated?.call();
    return ToolOutcome.success(
      jsonEncode({
        'action': 'delete',
        'deleted': existing.snapshot.name,
        'slug': existing.slug,
      }),
    );
  }

  Future<ToolOutcome> _setEnabled(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final targetName = (arguments['name'] as String?)?.trim() ?? '';
    if (targetName.isEmpty) {
      return const ToolOutcome.failure(
        'set_enabled 需要提供 Skill 的 name 或 slug',
        errorCode: 'invalidArguments',
      );
    }
    await repository.syncFromDisk();
    final existing = await repository.findByNameOrId(targetName);
    if (existing == null) {
      return ToolOutcome.failure(
        'Skill「$targetName」不存在',
        errorCode: 'missingInstallation',
      );
    }
    if (arguments['enabled'] case final bool enabled) {
      await repository.setEnabled(existing.id, enabled);
    }
    if (arguments['bindToAssistant'] case final bool bind) {
      await _bindAssistant(existing.id, bind);
    }
    onMutated?.call();
    final refreshed = (await repository.get(existing.id)) ?? existing;
    return ToolOutcome.success(
      jsonEncode({
        'action': 'set_enabled',
        'skill': _summary(
          refreshed,
          boundToAssistant: await _isBound(refreshed.id),
        ),
      }),
    );
  }

  Future<ToolOutcome> _importDir(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final rawPath = (arguments['path'] as String?)?.trim() ?? '';
    if (rawPath.isEmpty) {
      return const ToolOutcome.failure(
        'import_dir 需要提供目录路径 path',
        errorCode: 'invalidArguments',
      );
    }
    final hostPath = _resolveImportDirectory(rawPath, context);
    if (hostPath == null || !await Directory(hostPath).exists()) {
      return ToolOutcome.failure(
        '目录不存在：$rawPath',
        errorCode: 'invalidDirectory',
      );
    }
    final replaceName = (arguments['replaceName'] as String?)?.trim();
    final replaceTarget = replaceName != null && replaceName.isNotEmpty
        ? await repository.findByNameOrId(replaceName)
        : null;
    final installed = await repository.importFromDirectory(
      hostPath,
      replaceId: replaceTarget?.id,
      sourceLabel: '工作区目录 · $rawPath',
      cancellation: cancellation,
    );
    final bind = arguments['bindToAssistant'] as bool? ?? true;
    if (bind) await _bindAssistant(installed.id, true);
    onMutated?.call();
    return ToolOutcome.success(
      jsonEncode({
        'action': 'import_dir',
        'skill': _summary(
          installed,
          boundToAssistant: await _isBound(installed.id),
        ),
      }),
    );
  }

  Future<ToolOutcome> _importGitHub(
    Map<String, dynamic> arguments,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final repository = await _repository;
    final url = (arguments['url'] as String?)?.trim() ?? '';
    if (url.isEmpty) {
      return const ToolOutcome.failure(
        'import_github 需要提供 GitHub URL',
        errorCode: 'invalidArguments',
      );
    }
    final replaceName = (arguments['replaceName'] as String?)?.trim();
    final replaceTarget = replaceName != null && replaceName.isNotEmpty
        ? await repository.findByNameOrId(replaceName)
        : null;
    final installed = await repository.importFromGitHub(
      url,
      replaceId: replaceTarget?.id,
      cancellation: cancellation,
    );
    final bind = arguments['bindToAssistant'] as bool? ?? true;
    if (bind) await _bindAssistant(installed.id, true);
    onMutated?.call();
    return ToolOutcome.success(
      jsonEncode({
        'action': 'import_github',
        'skill': _summary(
          installed,
          boundToAssistant: await _isBound(installed.id),
        ),
      }),
    );
  }

  String? _resolveImportDirectory(String rawPath, ToolContext context) {
    final normalized = rawPath.replaceAll('\\', '/');
    if (normalized.startsWith('/')) {
      final envRoot = context.fileAccess?.binding.environmentRoot;
      if (envRoot != null && envRoot.isNotEmpty) {
        final inRootfs = p.normalize(p.join(envRoot, normalized.substring(1)));
        if (p.isWithin(p.normalize(envRoot), inRootfs) &&
            Directory(inRootfs).existsSync()) {
          return inRootfs;
        }
      }
      if (Directory(normalized).existsSync()) return normalized;
      return null;
    }
    if (context.workspaceDirectory.isEmpty) return null;
    final candidate = p.normalize(
      p.join(context.workspaceDirectory, normalized),
    );
    if (!p.isWithin(p.normalize(context.workspaceDirectory), candidate) &&
        candidate != p.normalize(context.workspaceDirectory)) {
      return null;
    }
    return candidate;
  }

  Map<String, String?> _parseFiles(Object? raw) {
    if (raw == null) return const {};
    if (raw is Map) {
      final result = <String, String?>{};
      for (final entry in raw.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value != null && value is! String) {
          throw const SkillFailure('invalidArguments', 'files 值必须是字符串或 null');
        }
        result[key] = value as String?;
      }
      return result;
    }
    if (raw is! List) {
      throw const SkillFailure('invalidArguments', 'files 必须是对象数组');
    }
    final result = <String, String?>{};
    for (final item in raw) {
      if (item is! Map || item['path'] is! String) {
        throw const SkillFailure('invalidArguments', 'files 每项必须包含字符串 path');
      }
      final path = item['path'] as String;
      final content = item['content'];
      if (content != null && content is! String) {
        throw const SkillFailure(
          'invalidArguments',
          'files.content 必须是字符串或 null',
        );
      }
      result[path] = content as String?;
    }
    return result;
  }

  Future<void> _bindAssistant(String skillId, bool bind) async {
    final id = assistantId;
    if (id == null) return;
    final assistant = await assistants.getById(id);
    if (assistant == null) return;
    final next = {...assistant.skillIds};
    if (bind) {
      next.add(skillId);
    } else {
      next.remove(skillId);
    }
    if (next.length == assistant.skillIds.length &&
        next.containsAll(assistant.skillIds)) {
      return;
    }
    await assistants.save(assistant.copyWith(skillIds: next));
  }

  Future<bool> _isBound(String skillId) async {
    final id = assistantId;
    if (id == null) return false;
    final assistant = await assistants.getById(id);
    return assistant?.skillIds.contains(skillId) ?? false;
  }

  bool _catalogChanged(
    List<SkillInstallation> before,
    List<SkillInstallation> after,
  ) {
    if (before.length != after.length) return true;
    for (var i = 0; i < before.length; i++) {
      final a = before[i];
      final b = after[i];
      if (a.id != b.id ||
          a.enabled != b.enabled ||
          a.snapshot.name != b.snapshot.name ||
          a.snapshot.description != b.snapshot.description) {
        return true;
      }
    }
    return false;
  }

  Map<String, dynamic> _summary(
    SkillInstallation item, {
    required bool boundToAssistant,
  }) => {
    'id': item.id,
    'slug': item.slug,
    'name': item.snapshot.name,
    'description': item.snapshot.description,
    'path': item.snapshot.guestPath,
    'source': item.snapshot.source,
    'enabled': item.enabled,
    'boundToAssistant': boundToAssistant,
    'files': item.snapshot.resources.keys.toList()..sort(),
  };
}
