import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/skill_installation.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../tools/tool.dart';

/// App file operations validate lexical paths and actual link targets. Shell
/// remains an app-UID process and is not constrained by these file checks.
Future<String> workspacePath(
  String root,
  String relative, {
  bool mustExist = true,
}) async {
  if (relative.contains('\u0000') ||
      relative.contains('\\') ||
      p.posix.isAbsolute(relative) ||
      p.posix.split(relative).contains('..')) {
    throw const WorkspaceFailure('invalidPath', '请使用工作区内的相对路径');
  }
  final base = p.normalize(p.absolute(root));
  if (await Directory(base).resolveSymbolicLinks() != base) {
    throw const WorkspaceFailure('invalidPath', '工作区目录已改变');
  }
  final normalized = p.posix.normalize(relative);
  var path = base;
  for (final component in p.posix.split(normalized)) {
    if (component == '.') continue;
    path = p.join(path, component);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      final resolved = await Link(path).resolveSymbolicLinks();
      if (!p.isWithin(base, resolved)) {
        throw const WorkspaceFailure('invalidPath', '文件链接越出工作区');
      }
    } else if (mustExist && type == FileSystemEntityType.notFound) {
      throw const WorkspaceFailure('fileMissing', '工作区文件已不存在');
    }
  }
  return path;
}

class WorkspaceFiles {
  WorkspaceFiles(this.repository);
  final WorkspaceRepository repository;
  static const maxCopyBytes = 64 * 1024 * 1024;

  Future<String> importAttachment(
    Workspace workspace,
    Attachment attachment,
    RunCancellation cancellation, {
    WorkspaceSnapshot? binding,
  }) async {
    final snapshot = binding ?? await repository.snapshot(workspace.id);
    final access = repository.files(snapshot);
    final relative = 'imports/${attachment.id}/${p.basename(attachment.name)}';
    try {
      if (await File(attachment.localPath).length() > maxCopyBytes) {
        throw const WorkspaceFailure('fileTooLarge', '单次导入文件上限为 64 MiB');
      }
      if ((await access.stat(relative, cancellation)).type == 'missing') {
        await access.importPath(relative, attachment.localPath, cancellation);
      }
      await repository.recordCopy(workspace.id, relative, {
        'kind': 'attachment',
        'id': attachment.id,
        'name': attachment.name,
      });
      return access.executionPath(relative);
    } on FileSystemException {
      throw WorkspaceFailure('importFailed', '无法复制附件「${attachment.name}」到工作区');
    }
  }

  Future<String> prepareSkill(
    WorkspaceSnapshot workspace,
    SkillSnapshot skill,
    RunCancellation cancellation, {
    required Future<void> Function() checkPermission,
  }) async {
    final access = repository.files(workspace);
    final temporary = await access.temporary();
    final staging = Directory(p.join(temporary.path, 'skill'));
    final relative = '.skills/${skill.id}/${skill.revision}-${generateId()}';
    try {
      await checkPermission();
      await staging.create();
      var total = 0;
      for (final entry in skill.resources.entries) {
        cancellation.throwIfCancelled();
        final source = File(
          await workspacePath(skill.installedPath, entry.key),
        );
        if (await source.length() != entry.value.size ||
            entry.value.size > 4 * 1024 * 1024) {
          throw const WorkspaceFailure('skillChanged', 'Skill 固定版本资源大小已改变');
        }
        final bytes = await source.readAsBytes();
        total += bytes.length;
        if (bytes.length != entry.value.size ||
            sha256.convert(bytes).toString() != entry.value.digest ||
            total > 32 * 1024 * 1024) {
          throw const WorkspaceFailure('skillChanged', 'Skill 固定版本资源已改变，请重新导入');
        }
        final file = File(p.join(staging.path, entry.key));
        await file.parent.create(recursive: true);
        await file.writeAsBytes(bytes);
      }
      await checkPermission();
      cancellation.throwIfCancelled();
      await access.importPath(relative, staging.path, cancellation);
      await checkPermission();
      await repository.recordCopy(workspace.id, relative, {
        'kind': 'skill',
        'id': skill.id,
        'revision': skill.revision,
      });
      return access.executionPath(relative);
    } on FileSystemException {
      throw const WorkspaceFailure(
        'skillCopyFailed',
        'Skill 工作区副本保存失败，请检查可用空间',
      );
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  Future<List<(String, int)>> list(
    Workspace workspace, [
    String relative = '.',
  ]) => _list(workspace, relative, RunCancellation());

  Future<List<(String, int)>> _list(
    Workspace workspace,
    String relative,
    RunCancellation cancellation,
  ) async {
    cancellation.throwIfCancelled();
    final access = repository.files(await repository.snapshot(workspace.id));
    final entries = await access.list(relative, cancellation);
    cancellation.throwIfCancelled();
    if (entries.length > 1000) {
      throw const WorkspaceFailure('directoryLimit', '目录条目超过 1000，请进入子目录查看');
    }
    return [
      for (final entry in entries)
        if (entry.type == 'file' || entry.type == 'directory')
          (entry.path, entry.type == 'directory' ? -1 : entry.size),
    ];
  }

  Stream<List<(String, int)>> watch(
    Workspace workspace, [
    String relative = '.',
  ]) {
    late final StreamController<List<(String, int)>> controller;
    StreamSubscription<FileSystemEvent>? changes;
    Timer? scheduled;
    Timer? polling;
    RunCancellation? readingCancellation;
    List<(String, int)>? previous;
    var active = false;
    var cancelled = false;
    var reading = false;
    var pending = false;
    var generation = 0;

    void report(Object error, StackTrace stack, int current) {
      if (!active || current != generation) return;
      previous = null;
      controller.addError(
        error is Failure
            ? error
            : const WorkspaceFailure('directoryRead', '无法读取工作区目录，请刷新后重试'),
        stack,
      );
    }

    Future<void> refresh() async {
      pending = true;
      if (!active || reading) return;
      reading = true;
      try {
        while (active && pending) {
          pending = false;
          final current = generation;
          try {
            final cancellation = RunCancellation();
            readingCancellation = cancellation;
            final entries = await _list(workspace, relative, cancellation);
            if (!active || current != generation) continue;
            final last = previous;
            if (last == null ||
                last.length != entries.length ||
                entries.indexed.any((entry) => entry.$2 != last[entry.$1])) {
              previous = entries;
              controller.add(entries);
            }
          } catch (error, stack) {
            report(error, stack, current);
          }
        }
      } finally {
        readingCancellation = null;
        reading = false;
      }
    }

    void scheduleRefresh() {
      if (!active) return;
      // 连续写入也按固定间隔刷新，避免一直等待最后一次事件。
      scheduled ??= Timer(const Duration(milliseconds: 200), () {
        scheduled = null;
        unawaited(refresh());
      });
    }

    void startPolling(int current) {
      if (!active || current != generation) return;
      polling ??= Timer.periodic(const Duration(seconds: 1), (_) {
        unawaited(refresh());
      });
      unawaited(refresh());
    }

    Future<void> start() async {
      if (cancelled) return;
      active = true;
      previous = null;
      final current = ++generation;
      try {
        final location = await workspacePath(workspace.rootPath, relative);
        if (!active || current != generation) return;
        if (FileSystemEntity.isWatchSupported) {
          changes = Directory(location).watch().listen(
            (_) {
              if (current == generation) scheduleRefresh();
            },
            onError: (Object error, StackTrace stack) => startPolling(current),
            onDone: () => startPolling(current),
            cancelOnError: true,
          );
        } else {
          startPolling(current);
          return;
        }
        await refresh();
      } on UnsupportedError {
        startPolling(current);
      } on FileSystemException {
        startPolling(current);
      } catch (error, stack) {
        report(error, stack, current);
      }
    }

    Future<void> stop() async {
      active = false;
      generation++;
      readingCancellation?.cancel();
      scheduled?.cancel();
      scheduled = null;
      polling?.cancel();
      polling = null;
      final subscription = changes;
      changes = null;
      await subscription?.cancel();
    }

    controller = StreamController<List<(String, int)>>(
      onListen: () => unawaited(start()),
      onPause: () => unawaited(stop()),
      onResume: () => unawaited(start()),
      onCancel: () {
        cancelled = true;
        return stop();
      },
    );
    return controller.stream;
  }

  Future<Attachment> artifact(
    WorkspaceSnapshot workspace,
    String relative,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    final access = repository.files(workspace);
    final temp = await access.temporary();
    final destination = File(
      p.join(
        context.artifactsDirectory,
        '${generateId()}-${p.basename(relative)}',
      ),
    );
    try {
      final staged = p.join(temp.path, 'artifact');
      await access.exportPath(relative, staged, cancellation);
      await destination.parent.create(recursive: true);
      await File(staged).copy(destination.path);
      return await context.storage.registerArtifact(
        conversationId: context.conversationId,
        path: destination.path,
        name: p.basename(relative),
      );
    } on FileSystemException {
      throw WorkspaceFailure('artifactFailed', '无法保存工作区产物「$relative」');
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<Map<String, String>> outputs(
    WorkspaceSnapshot workspace, {
    RunCancellation? cancellation,
  }) async {
    final access = repository.files(workspace);
    final cancel = cancellation ?? RunCancellation();
    final result = <String, String>{};
    var total = 0;
    Future<void> visit(String path) async {
      for (final entry in await access.list(path, cancel)) {
        if (path == '.' &&
            {'imports', '.skills'}.contains(p.basename(entry.path))) {
          continue;
        }
        if (entry.type == 'directory') {
          await visit(entry.path);
        } else if (entry.type == 'file') {
          total += entry.size;
          if (result.length >= 100 || total > maxCopyBytes) {
            throw const WorkspaceFailure(
              'artifactLimit',
              '工作区文件超过自动收集上限（100 个文件 / 64 MiB），原文件保留在工作区',
            );
          }
          final digest = (await access.stat(
            entry.path,
            cancel,
            withDigest: true,
          )).digest;
          if (digest == null || digest.isEmpty) {
            throw const WorkspaceFailure('fileChanged', '产物在收集期间已改变');
          }
          result[entry.path] = digest;
        }
      }
    }

    await visit('.');
    return result;
  }
}

String workspacePrompt(WorkspaceSnapshot? workspace) {
  if (workspace == null) return '';
  final mounts = workspace.storageMounts;
  final mountLine = mounts.isEmpty
      ? ''
      : '\n已挂载手机共享存储目录（与文件工具及 shell 同路径）：'
            '${mounts.map((m) => '${m.path}（${m.writable ? '可读写' : '只读'}）').join('、')}。';
  return '\n\n<cwd>\n${workspace.executionRoot}\n</cwd>\n'
      '当前工作区目录为 <cwd>。会话文件优先使用相对路径（如 foo.txt），也可使用绝对路径；~ 指向 HOME。'
      '${workspace.executable ? ' 附件副本位于 imports/<附件ID>/<原文件名>。' : ''}'
      '$mountLine';
}
