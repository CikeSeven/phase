import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../data/models/assistant.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/repositories/assistant_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import '../tools/tool.dart';
import 'skill_package.dart';

String _escapeXml(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String skillDiscoveryPrompt(
  List<SkillSnapshot> skills, {
  bool linuxAvailable = false,
}) {
  if (skills.isEmpty) return '';
  final list = [
    for (final s in skills)
      '  <skill name="${_escapeXml(s.name)}" slug="${_escapeXml(s.slug)}" path="${_escapeXml(s.guestPath)}">\n'
          '    <description>${_escapeXml(s.description)}</description>\n'
          '  </skill>',
  ].join('\n');
  return '\n\n<available_skills>\n$list\n</available_skills>\n'
      '任务与描述匹配时，用 read_skill 读取对应指导。'
      '${linuxAvailable ? ' Skill 位于各自 path 目录，包内脚本可直接经 shell 执行。' : ''}';
}

/// 实时读取当前助手已启用 Skill 的指导或辅助文本文件，不做哈希锁定。
class ReadSkillTool extends Tool {
  ReadSkillTool({
    SkillRepository? repository,
    Future<SkillRepository> Function()? loadRepository,
    required this.assistants,
    required this.assistantId,
    this.linuxAvailable = false,
  }) : assert(repository != null || loadRepository != null),
       _loadRepository = loadRepository ?? (() async => repository!);

  final Future<SkillRepository> Function() _loadRepository;
  final AssistantRepository assistants;
  final String? assistantId;
  final bool linuxAvailable;

  @override
  String get name => 'read_skill';

  @override
  String get description =>
      '读取已启用 Skill 的 SKILL.md 指导或目录内文本文件，长文本按 nextOffset 续读。';

  @override
  String get promptSnippet => '读取已启用 Skill 的指导与参考文件';

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'name': {
        'type': 'string',
        'description': 'Skill 名称或 slug（兼容旧参数 skillId）',
      },
      'skillId': {'type': 'string', 'description': '兼容参数：Skill ID 或名称'},
      'relativePath': {
        'type': 'string',
        'description': 'Skill 目录内相对路径，默认 SKILL.md',
      },
      'offset': {
        'type': 'integer',
        'minimum': 0,
        'description': '从上次结果的 nextOffset 继续读取',
      },
    },
    'additionalProperties': false,
  };

  @override
  ToolSource get source => ToolSource(
    kind: ToolSourceKind.builtIn,
    id: 'builtIn',
    originalName: name,
    definitionRevision: definitionDigest([name, description, inputSchema]),
    effectClass: ToolEffectClass.readOnly,
  );

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final target = (arguments['name'] ?? arguments['skillId'] ?? '').toString();
    final rel = arguments['relativePath'] ?? 'SKILL.md';
    return '读取 Skill「$target」的 $rel';
  }

  Future<Assistant?> _assistant() async {
    final id = assistantId;
    if (id == null) return null;
    try {
      return await assistants.getById(id);
    } on StorageFailure {
      rethrow;
    } catch (error) {
      throw StorageFailure('读取 Skill 助手范围失败', cause: error);
    }
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    try {
      final query = ((arguments['name'] ?? arguments['skillId']) as String?)
          ?.trim();
      if (query == null || query.isEmpty) {
        return const ToolOutcome.failure(
          '请提供要读取的 Skill 名称（name）',
          errorCode: 'invalidArguments',
        );
      }
      cancellation.throwIfCancelled();
      final repository = await _loadRepository();
      final installation = await repository.findByNameOrId(query);
      if (installation == null || !installation.enabled) {
        return ToolOutcome.failure(
          'Skill「$query」不存在或已停用',
          errorCode: 'skillDisabled',
        );
      }
      final assistant = await _assistant();
      if (assistant != null && !assistant.skillIds.contains(installation.id)) {
        return ToolOutcome.failure(
          'Skill「${installation.snapshot.name}」未绑定到当前助手，可先用 manage_skill(action: "set_enabled") 启用',
          errorCode: 'skillDenied',
        );
      }
      final path = skillRelativePath(
        arguments['relativePath'] as String? ?? 'SKILL.md',
      );
      final offset = arguments['offset'] as int? ?? 0;
      final result = await readSkillResource(
        installation.snapshot,
        path,
        offset: offset,
        cancellation: cancellation,
        includeFiles: path == 'SKILL.md' && offset == 0,
      );
      return ToolOutcome.success(jsonEncode(result));
    } on SkillFailure catch (error) {
      return ToolOutcome.failure(error.userMessage, errorCode: error.code);
    }
  }
}

/// 读取 Skill 目录内的文本文件（直接按路径读取，不做 SHA-256 哈希校验）。
Future<Map<String, dynamic>> readSkillResource(
  SkillSnapshot skill,
  String path, {
  int offset = 0,
  bool? includeFiles,
  required RunCancellation cancellation,
}) async {
  try {
    final safePath = skillRelativePath(path);
    final rootDir = Directory(skill.installedPath);
    final fullPath = p.normalize(p.join(rootDir.path, safePath));
    if (!p.isWithin(p.normalize(rootDir.path), fullPath)) {
      throw const SkillFailure('invalidPath', '资源路径越界');
    }
    final entityType = await FileSystemEntity.type(
      fullPath,
      followLinks: false,
    );
    if (entityType == FileSystemEntityType.link) {
      throw const SkillFailure('invalidPath', '不支持读取符号链接文件');
    }
    if (entityType == FileSystemEntityType.notFound) {
      throw SkillFailure('missingResource', 'Skill 中没有文件「$safePath」');
    }
    final file = File(fullPath);
    final resolvedRoot = await rootDir.resolveSymbolicLinks();
    final resolvedFile = await file.resolveSymbolicLinks();
    if (!p.isWithin(resolvedRoot, resolvedFile)) {
      throw const SkillFailure('invalidPath', '资源路径越界');
    }
    final length = await file.length();
    if (length > SkillLimits.fileBytes) {
      throw const SkillFailure('fileTooLarge', 'Skill 文件超过读取上限');
    }
    cancellation.throwIfCancelled();
    final bytes = await file.readAsBytes();
    final text = utf8.decode(bytes);
    if (text.contains('\u0000')) throw const FormatException();
    if (offset < 0 ||
        offset > text.length ||
        (offset < text.length &&
            offset > 0 &&
            _lowSurrogate(text.codeUnitAt(offset)))) {
      throw const SkillFailure('invalidOffset', '读取位置无效，请使用上次返回的 nextOffset');
    }
    var end = (offset + 6000).clamp(0, text.length);
    List<String>? files;
    final shouldList = includeFiles ?? (safePath == 'SKILL.md' && offset == 0);
    if (shouldList && await rootDir.exists()) {
      final list = <String>[];
      await for (final entity in rootDir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final rel = p
            .relative(entity.path, from: rootDir.path)
            .replaceAll('\\', '/');
        if (rel.split('/').any((part) => part.startsWith('.'))) continue;
        list.add(rel);
      }
      list.sort();
      files = list;
    }
    Map<String, dynamic> buildResult() => {
      'name': skill.name,
      'slug': skill.slug,
      'path': skill.guestPath,
      'source': skill.source,
      'relativePath': safePath,
      'files': ?files,
      'offset': offset,
      'nextOffset': end < text.length ? end : null,
      'content': text.substring(offset, end),
    };
    while (utf8.encode(jsonEncode(buildResult())).length > 10 * 1024 &&
        end > offset) {
      end = offset + (end - offset) ~/ 2;
    }
    if (end < text.length &&
        end > offset &&
        _lowSurrogate(text.codeUnitAt(end))) {
      end--;
    }
    cancellation.throwIfCancelled();
    return buildResult();
  } on FileSystemException catch (error) {
    final reason = switch (error.osError?.errorCode) {
      2 => '文件不存在',
      13 => '没有读取权限',
      _ => '文件无法读取',
    };
    throw SkillFailure('resourceUnavailable', '无法读取 Skill 文件「$path」：$reason');
  } on FormatException {
    throw SkillFailure('binaryResource', '文件「$path」不是 UTF-8 文本，无法直接读取');
  }
}

bool _lowSurrogate(int unit) => unit >= 0xdc00 && unit <= 0xdfff;
