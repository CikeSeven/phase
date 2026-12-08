import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/skill_installation.dart';
import '../tools/tool.dart';

/// 导入时的基础资源上限（只防越界与异常大包，不做 SHA-256 校验）。
abstract final class SkillLimits {
  static const archiveBytes = 32 * 1024 * 1024;
  static const totalBytes = 64 * 1024 * 1024;
  static const fileBytes = 8 * 1024 * 1024;
  static const entries = 512;
  static const depth = 16;
  static const pathLength = 240;
}

String skillRelativePath(String path, {bool directory = false}) {
  final normalized = path.replaceAll('\\', '/');
  final value = directory && normalized.endsWith('/')
      ? normalized.substring(0, normalized.length - 1)
      : normalized;
  final segments = value.split('/');
  if (value.isEmpty ||
      value.length > SkillLimits.pathLength ||
      value.contains(RegExp(r'[\x00-\x1f\x7f:]')) ||
      segments.length > SkillLimits.depth ||
      segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
    throw const SkillFailure('invalidPath', '资源路径无效，不能使用绝对路径或越界引用');
  }
  return value;
}

/// 将 Skill 名称转换为安全可读的目录名（`/skills/<slug>`）。
String slugifySkillName(String raw) {
  final trimmed = raw.trim().toLowerCase();
  final cleaned = trimmed
      .replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f\x7f]+'), '-')
      .replaceAll(RegExp(r'\s+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^[.-]+|[.-]+$'), '');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    throw const SkillFailure('invalidName', 'Skill 名称无效，请包含字母、数字或文字');
  }
  return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
}

class ParsedSkillFrontmatter {
  const ParsedSkillFrontmatter({
    required this.name,
    required this.description,
    required this.body,
  });

  final String name;
  final String description;
  final String body;
}

/// 解析 `SKILL.md` 的 YAML frontmatter 与正文。
ParsedSkillFrontmatter parseSkillFrontmatter(
  String text, {
  String? fallbackName,
}) {
  final normalized = text.replaceAll('\r\n', '\n');
  if (!normalized.startsWith('---\n')) {
    throw const SkillFailure(
      'frontmatter',
      'SKILL.md 必须以 YAML frontmatter（---）开头',
    );
  }
  final end = RegExp(r'\n---(?:\n|$)')
      .firstMatch(normalized.substring(4))
      ?.start;
  final boundary = end == null ? -1 : end + 4;
  if (boundary < 0 || boundary > 16 * 1024) {
    throw const SkillFailure('frontmatter', 'frontmatter 未闭合或超过 16 KiB');
  }
  final rawYaml = normalized.substring(4, boundary);
  final Object? yaml;
  try {
    yaml = loadYaml(rawYaml);
  } on YamlException catch (error) {
    throw SkillFailure('frontmatter', 'frontmatter YAML 格式无效：${error.message}');
  }
  if (yaml is! YamlMap || yaml.keys.any((key) => key is! String)) {
    throw const SkillFailure('frontmatter', 'frontmatter 必须是字段映射');
  }
  final rawName =
      (yaml['name'] is String ? (yaml['name'] as String).trim() : '').ifEmpty(
        fallbackName?.trim() ?? '',
      );
  final rawDesc = yaml['description'] is String
      ? (yaml['description'] as String).trim()
      : '';
  if (rawName.isEmpty ||
      rawName.length > 100 ||
      rawName.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
    throw const SkillFailure('frontmatter', 'name 必须为 1–100 字符的名称');
  }
  if (rawDesc.isEmpty || rawDesc.length > 1024) {
    throw const SkillFailure('frontmatter', 'description 必须为 1–1024 字符的说明');
  }
  final afterClose = normalized.indexOf('\n', boundary + 4);
  final body = afterClose < 0
      ? ''
      : normalized.substring(afterClose + 1).trim();
  return ParsedSkillFrontmatter(
    name: rawName,
    description: rawDesc,
    body: body,
  );
}

/// 生成合法转义的 `SKILL.md` 文档。
String buildSkillMarkdown({
  required String name,
  required String description,
  required String body,
}) {
  final cleanName = name.trim();
  final cleanDesc = description.trim().replaceAll(RegExp(r'\r?\n+'), ' ');
  if (cleanName.isEmpty || cleanName.length > 100) {
    throw const SkillFailure('frontmatter', 'name 必须为 1–100 字符的名称');
  }
  if (cleanDesc.isEmpty || cleanDesc.length > 1024) {
    throw const SkillFailure('frontmatter', 'description 必须为 1–1024 字符的说明');
  }
  final encodedName = jsonEncode(cleanName);
  final encodedDesc = jsonEncode(cleanDesc);
  final cleanBody = body.replaceAll('\r\n', '\n').trim();
  return '---\nname: $encodedName\ndescription: $encodedDesc\n---\n\n'
      '${cleanBody.isEmpty ? '# $cleanName' : cleanBody}\n';
}

class GitHubSkillTarget {
  const GitHubSkillTarget({
    required this.owner,
    required this.repo,
    this.ref,
    this.subDir,
  });

  final String owner;
  final String repo;
  final String? ref;
  final String? subDir;

  String get displayLabel =>
      subDir == null ? '$owner/$repo' : '$owner/$repo/$subDir';
}

/// 解析 GitHub 仓库/目录/文件链接（支持 `github.com`、`raw.githubusercontent.com` 及 `owner/repo[/subpath]` 简写）。
GitHubSkillTarget? parseGitHubSkillUrl(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return null;

  String cleanRepo(String raw) =>
      raw.endsWith('.git') ? raw.substring(0, raw.length - 4) : raw;

  if (!trimmed.startsWith('http://') &&
      !trimmed.startsWith('https://') &&
      !trimmed.startsWith('github.com/') &&
      !trimmed.startsWith('www.github.com/') &&
      !trimmed.startsWith('raw.githubusercontent.com/')) {
    final parts = trimmed
        .split('#')
        .first
        .split('?')
        .first
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.length >= 2 &&
        !parts[0].contains('.') &&
        RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(parts[0]) &&
        RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(parts[1])) {
      final repo = cleanRepo(parts[1]);
      if (repo.isEmpty) return null;
      return GitHubSkillTarget(
        owner: parts[0],
        repo: repo,
        subDir: parts.length > 2 ? parts.sublist(2).join('/') : null,
      );
    }
    return null;
  }

  final withScheme =
      trimmed.startsWith('http://') || trimmed.startsWith('https://')
      ? trimmed
      : 'https://$trimmed';
  final uri = Uri.tryParse(withScheme.split('#').first);
  if (uri == null || uri.host.isEmpty) return null;
  final host = uri.host.toLowerCase();
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return null;

  if (host == 'github.com' || host == 'www.github.com') {
    final owner = segments[0];
    final repo = cleanRepo(segments[1]);
    if (owner.isEmpty || repo.isEmpty) return null;
    String? ref;
    String? subDir;
    if (segments.length >= 4 &&
        (segments[2] == 'tree' || segments[2] == 'blob')) {
      ref = segments[3];
      if (segments.length > 4) {
        final rest = segments.sublist(4);
        if (segments[2] == 'blob') {
          subDir = rest.length > 1
              ? rest.sublist(0, rest.length - 1).join('/')
              : null;
        } else {
          subDir = rest.join('/');
        }
      }
    }
    return GitHubSkillTarget(
      owner: owner,
      repo: repo,
      ref: ref,
      subDir: subDir,
    );
  }

  if (host == 'raw.githubusercontent.com' && segments.length >= 4) {
    final owner = segments[0];
    final repo = cleanRepo(segments[1]);
    final ref = segments[2];
    final rest = segments.sublist(3);
    final subDir = rest.length > 1
        ? rest.sublist(0, rest.length - 1).join('/')
        : null;
    return GitHubSkillTarget(
      owner: owner,
      repo: repo,
      ref: ref,
      subDir: subDir,
    );
  }
  return null;
}

class PreparedSkill {
  PreparedSkill({
    required this.directory,
    required this.slug,
    required this.name,
    required this.description,
    required this.source,
    required this.resources,
  });

  final Directory directory;
  final String slug;
  final String name;
  final String description;
  final String source;
  final Map<String, SkillResource> resources;

  int get totalBytes =>
      resources.values.fold<int>(0, (total, item) => total + item.size);

  Future<void> discard() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

/// 将目录、ZIP 或 GitHub 仓库整理到临时目录并校验基本结构（不执行包内脚本）。
class SkillPackageReader {
  SkillPackageReader(this.stagingRoot, {Dio? dio})
    : _ownsDio = dio == null,
      _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 60),
              followRedirects: true,
            ),
          );

  final Directory stagingRoot;
  final bool _ownsDio;
  final Dio _dio;

  void close() {
    if (_ownsDio) {
      _dio.close(force: true);
    }
  }

  Future<PreparedSkill> prepare(
    String sourcePath, {
    required bool zip,
    required RunCancellation cancellation,
    String? sourceLabel,
    String? subDir,
  }) async {
    final staging = Directory(p.join(stagingRoot.path, generateId()));
    try {
      cancellation.throwIfCancelled();
      await staging.create(recursive: true);
      if (zip) {
        await _extractZip(File(sourcePath), staging, cancellation);
      } else {
        await _copyDirectory(Directory(sourcePath), staging, cancellation);
      }
      cancellation.throwIfCancelled();
      return await _finalizePrepared(
        staging,
        source:
            sourceLabel ??
            '${zip ? '本地 ZIP' : '本地目录'} · ${_cleanLabel(p.basename(sourcePath))}',
        zip: zip,
        subDir: subDir,
        cancellation: cancellation,
      );
    } catch (error) {
      await _cleanupDir(staging);
      if (error is Failure || error is ToolCancelled) rethrow;
      if (error is FileSystemException) {
        throw const SkillFailure('fileAccess', '无法复制或读取 Skill 文件，请检查权限与可用空间');
      }
      throw const SkillFailure('invalidPackage', 'Skill 包损坏或格式无效');
    }
  }

  Future<PreparedSkill> prepareFromGitHub(
    String url, {
    required RunCancellation cancellation,
  }) async {
    final target = parseGitHubSkillUrl(url);
    if (target == null) {
      throw const SkillFailure(
        'invalidUrl',
        '请输入有效的 GitHub 仓库或子目录链接（如 github.com/owner/repo）',
      );
    }
    final cancelToken = CancelToken();
    cancellation.whenCancelled.then((_) {
      if (!cancelToken.isCancelled) cancelToken.cancel('cancelled');
    });
    final staging = Directory(p.join(stagingRoot.path, generateId()));
    try {
      cancellation.throwIfCancelled();
      await staging.create(recursive: true);
      var ref = target.ref;
      if (ref == null || ref.isEmpty) {
        final repoInfo = await _dio.get<Map<String, dynamic>>(
          'https://api.github.com/repos/${target.owner}/${target.repo}',
          cancelToken: cancelToken,
          options: Options(
            headers: {'Accept': 'application/vnd.github.v3+json'},
          ),
        );
        ref = repoInfo.data?['default_branch'] as String? ?? 'main';
      }
      cancellation.throwIfCancelled();
      final zipFile = File(p.join(staging.path, '.download.zip'));
      final zipUrl =
          'https://codeload.github.com/${target.owner}/${target.repo}/zip/${Uri.encodeComponent(ref)}';
      await _dio.download(
        zipUrl,
        zipFile.path,
        cancelToken: cancelToken,
        onReceiveProgress: (received, total) {
          if (received > SkillLimits.archiveBytes ||
              (total > 0 && total > SkillLimits.archiveBytes)) {
            cancelToken.cancel('tooLarge');
          }
        },
      );
      cancellation.throwIfCancelled();
      final extractDir = Directory(p.join(staging.path, 'extracted'));
      await extractDir.create(recursive: true);
      await _extractZip(zipFile, extractDir, cancellation);
      await zipFile.delete();
      final prepared = await _finalizePrepared(
        extractDir,
        source: 'GitHub · ${target.displayLabel}',
        zip: true,
        subDir: target.subDir,
        cancellation: cancellation,
      );
      // 将最终目录移到顶层 staging，删除外层包装目录。
      final finalDir = Directory(p.join(stagingRoot.path, generateId()));
      await prepared.directory.rename(finalDir.path);
      await _cleanupDir(staging);
      return PreparedSkill(
        directory: finalDir,
        slug: prepared.slug,
        name: prepared.name,
        description: prepared.description,
        source: prepared.source,
        resources: prepared.resources,
      );
    } on DioException catch (error) {
      await _cleanupDir(staging);
      if (cancellation.isCancelled) throw const ToolCancelled();
      if (error.error == 'tooLarge') _tooLarge();
      final status = error.response?.statusCode;
      throw SkillFailure(
        'downloadFailed',
        status == 404
            ? '未找到该 GitHub 仓库或分支，请检查链接'
            : '从 GitHub 下载 Skill 失败${status != null ? '（HTTP $status）' : ''}',
      );
    } catch (error) {
      await _cleanupDir(staging);
      if (error is Failure || error is ToolCancelled) rethrow;
      throw const SkillFailure('downloadFailed', '从 GitHub 导入 Skill 失败');
    }
  }

  Future<PreparedSkill> _finalizePrepared(
    Directory staging, {
    required String source,
    required bool zip,
    String? subDir,
    required RunCancellation cancellation,
  }) async {
    var root = staging;
    if (zip) {
      final topEntries = await root
          .list(followLinks: false)
          .where(
            (e) =>
                !p.basename(e.path).startsWith('.') &&
                p.basename(e.path) != '__MACOSX',
          )
          .toList();
      if (topEntries.length == 1 && topEntries.single is Directory) {
        root = topEntries.single as Directory;
      }
    }
    if (subDir != null && subDir.trim().isNotEmpty) {
      final rel = skillRelativePath(subDir.trim(), directory: true);
      root = Directory(p.join(root.path, rel));
      if (!await root.exists()) {
        throw SkillFailure('missingSubDir', '包内不存在目录「$rel」');
      }
    }
    final entry = await _findSkillMd(root);
    if (entry == null) {
      throw const SkillFailure('missingEntry', '所选内容缺少 SKILL.md');
    }
    root = entry.parent;
    if (await entry.length() > 512 * 1024) {
      throw const SkillFailure('entryTooLarge', 'SKILL.md 超过 512 KiB');
    }
    final parsed = parseSkillFrontmatter(
      await entry.readAsString(),
      fallbackName: root.path == staging.path ? null : p.basename(root.path),
    );
    final resources = <String, SkillResource>{};
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      cancellation.throwIfCancelled();
      if (entity is! File) continue;
      final rel = p
          .relative(entity.path, from: root.path)
          .replaceAll('\\', '/');
      if (rel.split('/').any((part) => part.startsWith('.'))) continue;
      resources[rel] = SkillResource(size: await entity.length());
    }
    if (root.path != staging.path) {
      final flattened = await root.rename('${staging.path}-root');
      try {
        await staging.delete(recursive: true);
        await flattened.rename(staging.path);
      } catch (_) {
        await _cleanupDir(flattened);
        rethrow;
      }
    }
    return PreparedSkill(
      directory: staging,
      slug: slugifySkillName(parsed.name),
      name: parsed.name,
      description: parsed.description,
      source: source,
      resources: resources,
    );
  }

  Future<File?> _findSkillMd(Directory root) async {
    final direct = File(p.join(root.path, 'SKILL.md'));
    if (await direct.exists()) return direct;
    final lower = File(p.join(root.path, 'skill.md'));
    if (await lower.exists()) {
      return lower.rename(direct.path);
    }
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File &&
          p.basename(entity.path).toLowerCase() == 'skill.md') {
        if (p.basename(entity.path) != 'SKILL.md') {
          return entity.rename(p.join(entity.parent.path, 'SKILL.md'));
        }
        return entity;
      }
    }
    return null;
  }

  Future<void> _copyDirectory(
    Directory source,
    Directory destination,
    RunCancellation cancellation,
  ) async {
    if (!await source.exists()) {
      throw const SkillFailure('invalidDirectory', '所选目录不存在');
    }
    var count = 0;
    var total = 0;
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      cancellation.throwIfCancelled();
      final relative = p
          .relative(entity.path, from: source.path)
          .replaceAll('\\', '/');
      if (relative.split('/').any((part) => part.startsWith('.'))) continue;
      if (++count > SkillLimits.entries) _tooLarge();
      final safe = skillRelativePath(relative);
      if (entity is Link) {
        throw const SkillFailure('linkUnsupported', 'Skill 目录不支持符号链接');
      }
      final target = p.join(destination.path, safe);
      if (entity is Directory) {
        await Directory(target).create(recursive: true);
        continue;
      }
      if (entity is! File) continue;
      final len = await entity.length();
      total += len;
      if (len > SkillLimits.fileBytes || total > SkillLimits.totalBytes) {
        _tooLarge();
      }
      await File(target).parent.create(recursive: true);
      await entity.copy(target);
    }
  }

  Future<void> _extractZip(
    File source,
    Directory target,
    RunCancellation cancellation,
  ) async {
    if (await source.length() > SkillLimits.archiveBytes) _tooLarge();
    final bytes = await source.readAsBytes();
    cancellation.throwIfCancelled();
    final decoded = archive.ZipDecoder().decodeBytes(bytes);
    if (decoded.files.length > SkillLimits.entries) _tooLarge();
    var total = 0;
    for (final file in decoded.files) {
      cancellation.throwIfCancelled();
      if (file.name.contains('\\')) {
        throw const SkillFailure('invalidPath', 'ZIP 路径不支持反斜杠');
      }
      if (file.isSymbolicLink || (file.mode & 0xF000) == 0xA000) {
        throw const SkillFailure('linkUnsupported', 'ZIP 不支持符号链接');
      }
      final rawName = file.name;
      if (rawName.isEmpty ||
          rawName.contains('__MACOSX/') ||
          p.basename(rawName) == '.DS_Store') {
        continue;
      }
      final relative = skillRelativePath(rawName, directory: file.isDirectory);
      final destPath = p.join(target.path, relative);
      if (!p.isWithin(target.path, destPath)) {
        throw const SkillFailure('invalidPath', 'ZIP 包含越界路径');
      }
      if (file.isDirectory) {
        await Directory(destPath).create(recursive: true);
        continue;
      }
      if (file.size < 0 ||
          file.size > SkillLimits.fileBytes ||
          total + file.size > SkillLimits.totalBytes) {
        _tooLarge();
      }
      final content = file.content;
      total += content.length;
      if (content.length > SkillLimits.fileBytes ||
          total > SkillLimits.totalBytes) {
        _tooLarge();
      }
      await File(destPath).parent.create(recursive: true);
      await File(destPath).writeAsBytes(content, flush: true);
    }
  }

  String _cleanLabel(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
    return cleaned.substring(0, cleaned.length.clamp(0, 100));
  }

  Future<void> _cleanupDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // 临时目录清理失败不掩盖主错误。
    }
  }

  Never _tooLarge() => throw const SkillFailure(
    'packageTooLarge',
    'Skill 超过导入上限（ZIP 32 MiB、解压 64 MiB、单文件 8 MiB、512 个文件）',
  );
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
