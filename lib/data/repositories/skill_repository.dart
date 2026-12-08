import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../../core/utils/logger.dart';
import '../../features/skills/skill_package.dart';
import '../../features/tools/tool.dart';
import '../../features/workspace/process_driver.dart';
import '../datasources/local/app_database.dart';
import '../models/skill_installation.dart';
import '../models/ubuntu_filesystem_layout.dart';

part 'skill_repository.g.dart';

/// 基于扁平目录 `/skills/<slug>/` 的 Skill 仓储；磁盘目录为唯一真源。
///
/// 不做 SHA-256 逐文件哈希与版本快照锁定，AI 与用户可直接读写、在线编辑并自动扫盘同步。
class SkillRepository {
  SkillRepository(
    this._db,
    this.root, {
    Directory? stagingRoot,
    this._legacyRoot,
    this._bundledAssets,
    this._packageReader,
  }) : _stagingRoot = stagingRoot ?? Directory(p.join(root.path, '.staging'));

  final AppDatabase _db;

  /// Skill 根目录（Android 上即 `<rootfs>/skills`）。
  final Directory root;
  final Directory _stagingRoot;
  final Directory? _legacyRoot;
  final AssetBundle? _bundledAssets;
  final SkillPackageReader? _packageReader;
  SkillPackageReader? _ownedPackageReader;

  Future<void> _tail = Future.value();

  SkillPackageReader get packages =>
      _packageReader ??
      (_ownedPackageReader ??= SkillPackageReader(_stagingRoot));

  void close() {
    _ownedPackageReader?.close();
    _ownedPackageReader = null;
  }

  /// 解析并校验 Skill 目录内路径，禁止任何符号链接或越出 [root] 目录。
  Future<File> _resolveContainedFile(
    String installedPath,
    String relativePath, {
    required bool mustExist,
  }) async {
    final canonicalRoot = await root.resolveSymbolicLinks();
    final dirType = await FileSystemEntity.type(
      installedPath,
      followLinks: false,
    );
    if (dirType == FileSystemEntityType.link) {
      throw const SkillFailure('linkUnsupported', 'Skill 目录不支持符号链接');
    }
    if (!await Directory(installedPath).exists()) {
      throw const SkillFailure('missingInstallation', 'Skill 目录不存在');
    }
    final canonicalDir = await Directory(installedPath).resolveSymbolicLinks();
    if (!p.isWithin(canonicalRoot, canonicalDir)) {
      throw const SkillFailure('invalidPath', 'Skill 目录越出根目录');
    }
    final rel = skillRelativePath(relativePath);
    var current = canonicalDir;
    final parts = rel.split('/');
    for (var i = 0; i < parts.length; i++) {
      current = p.join(current, parts[i]);
      if (!p.isWithin(canonicalDir, current)) {
        throw const SkillFailure('invalidPath', 'Skill 资源路径越界');
      }
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link) {
        throw const SkillFailure('linkUnsupported', 'Skill 资源不支持符号链接');
      }
      if (mustExist && type == FileSystemEntityType.notFound) {
        throw SkillFailure('missingResource', 'Skill 文件不存在：$rel');
      }
    }
    return File(current);
  }

  SkillInstallation _entry(SkillInstallationRow row) => SkillInstallation(
    snapshot: SkillSnapshot.fromJson(
      jsonDecode(row.snapshotJson) as Map<String, dynamic>,
    ),
    installedAt: row.installedAt,
    enabled: row.enabled,
  );

  Future<List<SkillInstallation>> list() => _records(
    () async => (await (_db.select(
      _db.skillInstallations,
    )..orderBy([(t) => OrderingTerm.asc(t.name)])).get()).map(_entry).toList(),
  );

  Future<SkillInstallation?> get(String id) => _records(() async {
    final row = await (_db.select(
      _db.skillInstallations,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row == null ? null : _entry(row);
  });

  /// 按 id、slug 或不区分大小写的名称查找 Skill。
  Future<SkillInstallation?> findByNameOrId(String query) async {
    final needle = query.trim();
    if (needle.isEmpty) return null;
    final entries = await list();
    final lower = needle.toLowerCase();
    for (final entry in entries) {
      if (entry.id == needle ||
          entry.slug.toLowerCase() == lower ||
          entry.snapshot.name.toLowerCase() == lower) {
        return entry;
      }
    }
    return null;
  }

  Stream<List<SkillInstallation>> watch() async* {
    try {
      yield* (_db.select(_db.skillInstallations)
            ..orderBy([(t) => OrderingTerm.asc(t.name)]))
          .watch()
          .map((rows) => rows.map(_entry).toList());
    } catch (error) {
      throw StorageFailure('读取 Skill 列表失败', cause: error);
    }
  }

  Future<void> initialize() => _exclusive(() async {
    await _files(() async {
      if (!await root.exists()) await root.create(recursive: true);
      if (await _stagingRoot.exists()) {
        await _stagingRoot.delete(recursive: true);
      }
    });
    await _migrateLegacySkillsIfNeeded();
    await _seedBuiltinSkills();
    await _syncFromDiskLocked();
  });

  /// 扫描磁盘 `/skills/<slug>/` 同步到数据库，同时清理已被删除的孤儿记录与助手引用。
  Future<List<SkillInstallation>> syncFromDisk() =>
      _exclusive(_syncFromDiskLocked);

  Future<List<SkillInstallation>> _syncFromDiskLocked() async {
    await _files(() async {
      if (!await root.exists()) await root.create(recursive: true);
    });
    final existingRows = await list();
    final bySlug = <String, SkillInstallation>{
      for (final item in existingRows) item.slug: item,
    };
    final byId = <String, SkillInstallation>{
      for (final item in existingRows) item.id: item,
    };
    final seenIds = <String>{};
    final seenNames = <String>{};

    final canonicalRoot = await _files(() => root.resolveSymbolicLinks());
    final dirs = <Directory>[];
    await _files(() async {
      await for (final entity in root.list(followLinks: false)) {
        if (entity is Directory && !p.basename(entity.path).startsWith('.')) {
          final resolved = await entity.resolveSymbolicLinks();
          if (p.isWithin(canonicalRoot, resolved)) {
            dirs.add(entity);
          }
        }
      }
    });
    dirs.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));

    final pending =
        <
          ({
            String id,
            String name,
            SkillSnapshot snapshot,
            DateTime installedAt,
            bool enabled,
          })
        >[];

    for (final dir in dirs) {
      final slug = p.basename(dir.path);
      final skillFilePath = p.join(dir.path, 'SKILL.md');
      final skillType = await FileSystemEntity.type(
        skillFilePath,
        followLinks: false,
      );
      if (skillType != FileSystemEntityType.file) continue;
      final skillFile = File(skillFilePath);
      ParsedSkillFrontmatter parsed;
      try {
        parsed = parseSkillFrontmatter(
          await skillFile.readAsString(),
          fallbackName: slug,
        );
      } on Object {
        // 无效目录跳过，不阻断其他 Skill。
        continue;
      }
      final existing = bySlug[slug] ?? byId[slug];
      var displayName = parsed.name;
      if (!seenNames.add(displayName.toLowerCase())) {
        displayName = '$displayName ($slug)';
        seenNames.add(displayName.toLowerCase());
      }
      final resources = await _scanResources(dir);
      final id = existing?.id ?? slug;
      final snapshot = SkillSnapshot(
        id: id,
        slug: slug,
        name: displayName,
        description: parsed.description,
        source: existing?.snapshot.source ?? '本地目录',
        installedPath: dir.path,
        resources: resources,
        builtin: existing?.snapshot.builtin ?? (slug == 'skill-creator'),
      );
      final now = existing?.installedAt ?? DateTime.now();
      final enabled = existing?.enabled ?? true;
      pending.add((
        id: id,
        name: snapshot.name,
        snapshot: snapshot,
        installedAt: now,
        enabled: enabled,
      ));
      seenIds.add(id);
    }

    // 在单事务中先清理孤儿及可能发生名称互换碰撞的行，再写入最新快照，避免 UNIQUE(name) 冲突。
    final orphanedIds = [
      for (final item in existingRows)
        if (!seenIds.contains(item.id)) item.id,
    ];
    final nextNames = {for (final item in pending) item.name};
    final collidingIds = [
      for (final item in existingRows)
        if (seenIds.contains(item.id) &&
            nextNames.contains(item.snapshot.name) &&
            pending.any(
              (next) => next.id != item.id && next.name == item.snapshot.name,
            ))
          item.id,
    ];
    await _records(
      () => _db.transaction(() async {
        if (orphanedIds.isNotEmpty) {
          for (final id in orphanedIds) {
            await (_db.delete(
              _db.skillInstallations,
            )..where((t) => t.id.equals(id))).go();
          }
          final removeSet = orphanedIds.toSet();
          for (final row in await _db.select(_db.assistants).get()) {
            final bound = (jsonDecode(row.skillIdsJson) as List).cast<String>();
            final next = bound.where((id) => !removeSet.contains(id)).toList();
            if (next.length == bound.length) continue;
            await (_db.update(
              _db.assistants,
            )..where((t) => t.id.equals(row.id))).write(
              AssistantsCompanion(skillIdsJson: Value(jsonEncode(next))),
            );
          }
        }
        for (final id in collidingIds) {
          await (_db.delete(
            _db.skillInstallations,
          )..where((t) => t.id.equals(id))).go();
        }
        for (final item in pending) {
          await _db
              .into(_db.skillInstallations)
              .insertOnConflictUpdate(
                SkillInstallationsCompanion.insert(
                  id: item.id,
                  name: item.name,
                  snapshotJson: jsonEncode(item.snapshot.toJson()),
                  installedAt: item.installedAt,
                  enabled: Value(item.enabled),
                  deleting: const Value(false),
                ),
              );
        }
      }),
    );
    return list();
  }

  /// 直接创建或更新 Skill 目录与文件（AI 与 UI 共用）。
  Future<SkillInstallation> createOrUpdate({
    String? id,
    required String name,
    required String description,
    required String body,
    Map<String, String?> files = const {},
    String source = 'AI 创建',
    bool? enabled,
    bool builtin = false,
  }) => _exclusive(() async {
    final skillMd = buildSkillMarkdown(
      name: name,
      description: description,
      body: body,
    );
    return _writeSkillContentLocked(
      replaceId: id,
      skillMd: skillMd,
      extraFiles: files,
      source: source,
      enabled: enabled,
      builtin: builtin,
    );
  });

  /// 通过完整 `SKILL.md` 文本导入或更新（支持粘贴 Markdown 导入与 AI 直写）。
  Future<SkillInstallation> importFromMarkdown(
    String rawMarkdown, {
    String? replaceId,
    Map<String, String?> extraFiles = const {},
    String source = '粘贴导入',
    bool? enabled,
  }) => _exclusive(
    () => _writeSkillContentLocked(
      replaceId: replaceId,
      skillMd: rawMarkdown,
      extraFiles: extraFiles,
      source: source,
      enabled: enabled,
    ),
  );

  Future<SkillInstallation> _writeSkillContentLocked({
    String? replaceId,
    required String skillMd,
    Map<String, String?> extraFiles = const {},
    required String source,
    bool? enabled,
    bool builtin = false,
  }) async {
    final parsed = parseSkillFrontmatter(skillMd);
    final entries = await list();
    final old = replaceId == null
        ? null
        : entries.where((e) => e.id == replaceId).firstOrNull;
    if (replaceId != null && old == null) {
      throw const SkillFailure('missingInstallation', '要更新的 Skill 不存在');
    }
    final slug = old?.slug ?? slugifySkillName(parsed.name);
    final duplicate = entries
        .where(
          (e) =>
              e.id != old?.id &&
              (e.slug.toLowerCase() == slug.toLowerCase() ||
                  e.snapshot.name.toLowerCase() == parsed.name.toLowerCase()),
        )
        .firstOrNull;
    if (duplicate != null) {
      throw SkillFailure(
        'duplicateName',
        '已有同名 Skill「${duplicate.snapshot.name}」',
      );
    }
    final targetDir = Directory(p.join(root.path, slug));
    await _files(() async {
      await targetDir.create(recursive: true);
      await File(p.join(targetDir.path, 'SKILL.md'))
          .writeAsString(skillMd, flush: true);
      for (final entry in extraFiles.entries) {
        final rel = skillRelativePath(entry.key);
        if (rel == 'SKILL.md') continue;
        final file = File(p.join(targetDir.path, rel));
        if (entry.value == null) {
          if (await file.exists()) await file.delete();
        } else {
          await file.parent.create(recursive: true);
          await file.writeAsString(entry.value!, flush: true);
        }
      }
    });
    final resources = await _scanResources(targetDir);
    final id = old?.id ?? slug;
    final now = DateTime.now();
    final snapshot = SkillSnapshot(
      id: id,
      slug: slug,
      name: parsed.name,
      description: parsed.description,
      source: old?.snapshot.source ?? source,
      installedPath: targetDir.path,
      resources: resources,
      builtin: old?.snapshot.builtin ?? builtin,
    );
    final finalEnabled = enabled ?? old?.enabled ?? true;
    await _upsertRow(
      id: id,
      name: snapshot.name,
      snapshot: snapshot,
      installedAt: old?.installedAt ?? now,
      enabled: finalEnabled,
    );
    return SkillInstallation(
      snapshot: snapshot,
      installedAt: old?.installedAt ?? now,
      enabled: finalEnabled,
    );
  }

  /// 读取 Skill 内指定文本文件的完整 UTF-8 内容（供详情页在线查看与编辑）。
  Future<({SkillInstallation entry, String content, bool editable})>
  readResourceText(String id, String relativePath) async {
    final entry = await get(id);
    if (entry == null) {
      throw const SkillFailure('missingInstallation', 'Skill 不存在');
    }
    final file = await _resolveContainedFile(
      entry.snapshot.installedPath,
      relativePath,
      mustExist: true,
    );
    final bytes = await file.readAsBytes();
    if (bytes.any((b) => b == 0)) {
      throw const SkillFailure('binaryResource', '该文件是二进制内容，不支持文本编辑');
    }
    try {
      final text = utf8.decode(bytes);
      return (
        entry: entry,
        content: text,
        editable: bytes.length <= 512 * 1024,
      );
    } on FormatException {
      throw const SkillFailure('binaryResource', '该文件不是有效的 UTF-8 文本');
    }
  }

  /// 在线编辑或新建 Skill 内的任意文本文件（修改 `SKILL.md` 时同步刷新元数据）。
  Future<SkillInstallation> writeResource(
    String id,
    String relativePath,
    String content,
  ) => _exclusive(() async {
    final entry = await get(id);
    if (entry == null) {
      throw const SkillFailure('missingInstallation', 'Skill 不存在');
    }
    final rel = skillRelativePath(relativePath);
    ParsedSkillFrontmatter? updatedMeta;
    if (rel == 'SKILL.md') {
      updatedMeta = parseSkillFrontmatter(content, fallbackName: entry.slug);
      final others = await list();
      final conflict = others
          .where(
            (e) =>
                e.id != id &&
                e.snapshot.name.toLowerCase() ==
                    updatedMeta!.name.toLowerCase(),
          )
          .firstOrNull;
      if (conflict != null) {
        throw SkillFailure(
          'duplicateName',
          '已有同名 Skill「${conflict.snapshot.name}」',
        );
      }
    }
    final dir = Directory(entry.snapshot.installedPath);
    final file = await _resolveContainedFile(dir.path, rel, mustExist: false);
    await _files(() async {
      await file.parent.create(recursive: true);
      await file.writeAsString(content, flush: true);
    });
    final resources = await _scanResources(dir);
    final snapshot = entry.snapshot.copyWith(
      name: updatedMeta?.name ?? entry.snapshot.name,
      description: updatedMeta?.description ?? entry.snapshot.description,
      resources: resources,
    );
    await _upsertRow(
      id: entry.id,
      name: snapshot.name,
      snapshot: snapshot,
      installedAt: entry.installedAt,
      enabled: entry.enabled,
    );
    return entry.copyWith(snapshot: snapshot);
  });

  /// 删除 Skill 内的单个辅助文件（不允许删除入口 `SKILL.md`）。
  Future<SkillInstallation> deleteResource(String id, String relativePath) =>
      _exclusive(() async {
        final entry = await get(id);
        if (entry == null) {
          throw const SkillFailure('missingInstallation', 'Skill 不存在');
        }
        final rel = skillRelativePath(relativePath);
        if (rel == 'SKILL.md') {
          throw const SkillFailure('cannotDeleteEntry', '不能删除入口文件 SKILL.md');
        }
        final dir = Directory(entry.snapshot.installedPath);
        final file = await _resolveContainedFile(
          dir.path,
          rel,
          mustExist: false,
        );
        await _files(() async {
          if (await file.exists()) await file.delete();
        });
        final resources = await _scanResources(dir);
        final snapshot = entry.snapshot.copyWith(resources: resources);
        await _upsertRow(
          id: entry.id,
          name: snapshot.name,
          snapshot: snapshot,
          installedAt: entry.installedAt,
          enabled: entry.enabled,
        );
        return entry.copyWith(snapshot: snapshot);
      });

  /// 安装已准备好的 Skill 包到 `/skills/<slug>/`。
  Future<SkillInstallation> install(
    PreparedSkill package,
    RunCancellation cancellation, {
    String? replaceId,
  }) => _exclusive(() async {
    cancellation.throwIfCancelled();
    final entries = await list();
    final old = replaceId == null
        ? null
        : entries.where((e) => e.id == replaceId).firstOrNull;
    if (replaceId != null && old == null) {
      throw const SkillFailure('missingInstallation', '要更新的 Skill 不存在');
    }
    final slug = old?.slug ?? package.slug;
    final sameName = entries
        .where(
          (e) =>
              e.id != old?.id &&
              (e.slug.toLowerCase() == slug.toLowerCase() ||
                  e.snapshot.name.toLowerCase() == package.name.toLowerCase()),
        )
        .firstOrNull;
    if (sameName != null) {
      throw SkillFailure(
        'duplicateName',
        '已有同名 Skill「${sameName.snapshot.name}」，可直接更新或换一个名称',
      );
    }
    final targetDir = Directory(p.join(root.path, slug));
    await _files(() async {
      await root.create(recursive: true);
      if (await targetDir.exists()) {
        await targetDir.delete(recursive: true);
      }
      await _moveOrCopyDirectory(package.directory, targetDir);
    });
    final resources = await _scanResources(targetDir);
    final id = old?.id ?? slug;
    final now = DateTime.now();
    final snapshot = SkillSnapshot(
      id: id,
      slug: slug,
      name: package.name,
      description: package.description,
      source: package.source,
      installedPath: targetDir.path,
      resources: resources,
      builtin: old?.snapshot.builtin ?? false,
    );
    final enabled = old?.enabled ?? true;
    await _upsertRow(
      id: id,
      name: snapshot.name,
      snapshot: snapshot,
      installedAt: old?.installedAt ?? now,
      enabled: enabled,
    );
    return SkillInstallation(
      snapshot: snapshot,
      installedAt: old?.installedAt ?? now,
      enabled: enabled,
    );
  });

  Future<SkillInstallation> importFromDirectory(
    String sourcePath, {
    String? replaceId,
    String? sourceLabel,
    RunCancellation? cancellation,
  }) async {
    final cancel = cancellation ?? RunCancellation();
    final prepared = await packages.prepare(
      sourcePath,
      zip: false,
      sourceLabel: sourceLabel,
      cancellation: cancel,
    );
    try {
      return await install(prepared, cancel, replaceId: replaceId);
    } finally {
      await prepared.discard();
    }
  }

  Future<SkillInstallation> importFromGitHub(
    String url, {
    String? replaceId,
    RunCancellation? cancellation,
  }) async {
    final cancel = cancellation ?? RunCancellation();
    final prepared = await packages.prepareFromGitHub(
      url,
      cancellation: cancel,
    );
    try {
      return await install(prepared, cancel, replaceId: replaceId);
    } finally {
      await prepared.discard();
    }
  }

  Future<void> setEnabled(String id, bool enabled) => _exclusive(() async {
    final entry = await get(id);
    if (entry == null) {
      throw const SkillFailure('missingInstallation', 'Skill 不存在');
    }
    await _records(
      () => (_db.update(_db.skillInstallations)..where((t) => t.id.equals(id)))
          .write(SkillInstallationsCompanion(enabled: Value(enabled))),
    );
  });

  Future<void> delete(String id) => _exclusive(() async {
    final entry = await get(id);
    if (entry != null) {
      final dir = Directory(entry.snapshot.installedPath);
      await _files(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
    }
    await _removeRecordsAndAssistantBindings([id]);
  });

  Future<void> _migrateLegacySkillsIfNeeded() async {
    final existing = await list();
    for (final entry in existing) {
      final currentPath = entry.snapshot.installedPath;
      if (currentPath.isEmpty || p.isWithin(root.path, currentPath)) continue;
      final oldDir = Directory(currentPath);
      if (!await oldDir.exists()) continue;
      final slug = slugifySkillName(entry.snapshot.name);
      final targetDir = Directory(p.join(root.path, slug));
      try {
        if (!await targetDir.exists()) {
          await _copyRecursive(oldDir, targetDir);
        }
        final resources = await _scanResources(targetDir);
        final updated = entry.snapshot.copyWith(
          slug: slug,
          installedPath: targetDir.path,
          resources: resources,
        );
        await _upsertRow(
          id: entry.id,
          name: updated.name,
          snapshot: updated,
          installedAt: entry.installedAt,
          enabled: entry.enabled,
        );
      } on Object {
        AppLogger.warning('迁移旧版 Skill「${entry.snapshot.name}」失败，已跳过');
      }
    }
    final legacy = _legacyRoot;
    if (legacy != null && legacy.path != root.path) {
      final legacyVersions = Directory(p.join(legacy.path, 'versions'));
      if (await legacyVersions.exists()) {
        await for (final idDir in legacyVersions.list(followLinks: false)) {
          if (idDir is! Directory) continue;
          Directory? newest;
          DateTime? newestMod;
          await for (final revDir in idDir.list(followLinks: false)) {
            if (revDir is! Directory) continue;
            final entryFile = File(p.join(revDir.path, 'SKILL.md'));
            if (!await entryFile.exists()) continue;
            final mod = (await entryFile.stat()).modified;
            if (newest == null || mod.isAfter(newestMod!)) {
              newest = revDir;
              newestMod = mod;
            }
          }
          if (newest == null) continue;
          try {
            final content = await File(p.join(newest.path, 'SKILL.md'))
                .readAsString();
            final parsed = parseSkillFrontmatter(
              content,
              fallbackName: p.basename(idDir.path),
            );
            final slug = slugifySkillName(parsed.name);
            final targetDir = Directory(p.join(root.path, slug));
            if (!await targetDir.exists()) {
              await _copyRecursive(newest, targetDir);
            }
          } on Object {
            AppLogger.warning('迁移旧版目录「${p.basename(idDir.path)}」失败，已跳过');
          }
        }
      }
      final legacyStaging = Directory(p.join(legacy.path, 'staging'));
      try {
        if (await legacyStaging.exists()) {
          await legacyStaging.delete(recursive: true);
        }
      } on FileSystemException {
        // 清理旧暂存失败不影响启动。
      }
    }
  }

  Future<void> _seedBuiltinSkills() async {
    final assets = _bundledAssets;
    if (assets == null) return;
    final receipt = File(p.join(root.path, '.seeded-skill-creator'));
    if (await receipt.exists()) return;
    const slug = 'skill-creator';
    final dir = Directory(p.join(root.path, slug));
    final skillFile = File(p.join(dir.path, 'SKILL.md'));
    try {
      if (!await skillFile.exists()) {
        final content = await assets.loadString(
          'assets/skills/skill-creator/SKILL.md',
        );
        await dir.create(recursive: true);
        await skillFile.writeAsString(content, flush: true);
        final parsed = parseSkillFrontmatter(content, fallbackName: slug);
        final resources = await _scanResources(dir);
        final snapshot = SkillSnapshot(
          id: slug,
          slug: slug,
          name: parsed.name,
          description: parsed.description,
          source: '内置',
          installedPath: dir.path,
          resources: resources,
          builtin: true,
        );
        await _upsertRow(
          id: slug,
          name: snapshot.name,
          snapshot: snapshot,
          installedAt: DateTime.now(),
          enabled: true,
        );
      }
      await receipt.writeAsString('1\n', flush: true);
    } on Object {
      AppLogger.warning('初始化内置 skill-creator 失败');
    }
  }

  Future<Map<String, SkillResource>> _scanResources(Directory dir) async {
    final resources = <String, SkillResource>{};
    if (!await dir.exists()) return resources;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final rel = p.relative(entity.path, from: dir.path).replaceAll('\\', '/');
      if (rel.split('/').any((part) => part.startsWith('.'))) continue;
      resources[rel] = SkillResource(size: await entity.length());
    }
    return resources;
  }

  Future<void> _upsertRow({
    required String id,
    required String name,
    required SkillSnapshot snapshot,
    required DateTime installedAt,
    required bool enabled,
  }) => _records(
    () => _db
        .into(_db.skillInstallations)
        .insertOnConflictUpdate(
          SkillInstallationsCompanion.insert(
            id: id,
            name: name,
            snapshotJson: jsonEncode(snapshot.toJson()),
            installedAt: installedAt,
            enabled: Value(enabled),
            deleting: const Value(false),
          ),
        ),
  );

  Future<void> _removeRecordsAndAssistantBindings(List<String> ids) => _records(
    () => _db.transaction(() async {
      for (final id in ids) {
        await (_db.delete(
          _db.skillInstallations,
        )..where((t) => t.id.equals(id))).go();
      }
      final removeSet = ids.toSet();
      for (final row in await _db.select(_db.assistants).get()) {
        final bound = (jsonDecode(row.skillIdsJson) as List).cast<String>();
        final next = bound.where((id) => !removeSet.contains(id)).toList();
        if (next.length == bound.length) continue;
        await (_db.update(_db.assistants)..where((t) => t.id.equals(row.id)))
            .write(AssistantsCompanion(skillIdsJson: Value(jsonEncode(next))));
      }
    }),
  );

  Future<void> _moveOrCopyDirectory(Directory source, Directory target) async {
    try {
      await source.rename(target.path);
    } on FileSystemException {
      await _copyRecursive(source, target);
      if (await source.exists()) await source.delete(recursive: true);
    }
  }

  Future<void> _copyRecursive(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      final rel = p.relative(entity.path, from: source.path);
      final dest = p.join(target.path, rel);
      if (entity is Directory) {
        await Directory(dest).create(recursive: true);
      } else if (entity is File) {
        await File(dest).parent.create(recursive: true);
        await entity.copy(dest);
      }
    }
  }

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<T> _records<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Failure {
      rethrow;
    } catch (error) {
      throw StorageFailure('Skill 记录读取或保存失败', cause: error);
    }
  }

  Future<T> _files<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FileSystemException {
      throw const SkillFailure('fileAccess', 'Skill 文件读写失败，请检查存储空间后重试');
    }
  }
}

@Riverpod(keepAlive: true)
Future<SkillRepository> skillRepository(Ref ref) async {
  final database = await ref.watch(appDatabaseProvider.future);
  final documents = await getApplicationDocumentsDirectory();
  final legacyRoot = Directory(p.join(documents.path, 'skills'));
  Directory skillsRoot = legacyRoot;
  Directory stagingRoot = Directory(p.join(legacyRoot.path, '.staging'));
  try {
    final info = await ref.read(processDriverProvider).info();
    final layout = UbuntuFilesystemLayout(info.rootDirectory);
    skillsRoot = Directory(layout.skills);
    stagingRoot = Directory(p.join(layout.staging, 'skills'));
  } on Object {
    // 非 Android 或测试环境回退至应用文档目录。
  }
  final repository = SkillRepository(
    database,
    skillsRoot,
    stagingRoot: stagingRoot,
    legacyRoot: legacyRoot,
    bundledAssets: rootBundle,
  );
  ref.onDispose(repository.close);
  await repository.initialize();
  return repository;
}

@riverpod
Stream<List<SkillInstallation>> skillInstallations(Ref ref) async* {
  yield* (await ref.watch(skillRepositoryProvider.future)).watch();
}
