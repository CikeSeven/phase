import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/secure_key_storage.dart';
import 'package:phase/data/models/ssh_profile.dart';
import 'package:phase/data/repositories/project_repository.dart';
import 'package:phase/data/repositories/ssh_profile_repository.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/projects/project_path_display.dart';

import '../../support/fake_secure_storage.dart';
import '../../support/test_database.dart';

import 'package:phase/core/widgets/icons/icons.dart';

void main() {
  group('project_path_display', () {
    test('隐藏 /projects/<id> 与 /sessions/<id> 绝对前缀并正确拆分面包屑', () {
      expect(formatProjectPath('/projects/p1', projectId: 'p1'), '项目根目录');
      expect(
        formatProjectPath('/projects/p1/src/main.dart', projectId: 'p1'),
        'src/main.dart',
      );
      expect(formatProjectPath('/sessions/s9/notes/a.md'), 'notes/a.md');
      expect(formatProjectPath('.'), '项目根目录');
      expect(splitProjectPath('/projects/p1/a/b/c.py', projectId: 'p1'), [
        'a',
        'b',
        'c.py',
      ]);
      expect(splitProjectPath('/projects/p1', projectId: 'p1'), isEmpty);
    });

    test('格式化文件大小、图标与可读类型标签', () {
      expect(formatFileSize(-1), '');
      expect(formatFileSize(512), '512 B');
      expect(formatFileSize(2048), '2.0 KiB');
      expect(formatFileSize(3 * 1024 * 1024), '3.0 MiB');

      expect(projectFileIcon('dir', isDirectory: true), QiaoyueIcons.folder);
      expect(projectFileIcon('lib/app.dart'), QiaoyueIcons.fileDart);
      expect(projectFileIcon('Dockerfile'), QiaoyueIcons.fileContainer);
      expect(projectFileIcon('notes.unknownext'), QiaoyueIcons.file);
      expect(projectFileIcon('run.sh'), QiaoyueIcons.fileScript);
      expect(projectFileIcon('photo.png'), QiaoyueIcons.fileImage);
      expect(projectFileTypeLabel('dir', isDirectory: true), '文件夹');
      expect(projectFileTypeLabel('app.dart'), 'Dart 源码');
      expect(projectFileTypeLabel('README.md'), 'Markdown 文档');
      expect(projectFileTypeLabel('main.swift'), 'Swift 源码');
    });
  });

  group('ProjectRepository', () {
    test('创建项目同步建工作区、支持绑定远端 SSH 与校验非法项目名', () async {
      final fixture = createTestDatabase(name: 'projects_feature');
      final db = fixture.database;
      final workspaces = WorkspaceRepository(db, fixture.directory);
      final sshRepo = SshProfileRepository(
        db,
        SecureKeyStorage(FakeSecureStorage()),
      );
      final projects = ProjectRepository(db, workspaces);
      addTearDown(() async {
        await db.close();
        fixture.directory.deleteSync(recursive: true);
      });

      await expectLater(
        projects.create('   '),
        throwsA(isA<OperationFailure>()),
      );

      final proj = await projects.create('相月移动端');
      expect(proj.name, '相月移动端');
      final ws = await workspaces.get(proj.workspaceId);
      expect(ws, isNotNull);

      final savedSsh = await sshRepo.save(
        id: 'ssh-proj',
        name: 'Remote Dev',
        host: '10.0.0.5',
        port: 22,
        username: 'dev',
        authKind: SshAuthKind.password,
        defaultRemoteRoot: '/home/dev/phase',
      );
      await workspaces.bindSshProfile(proj.workspaceId, savedSsh.id);
      final snap = await workspaces.snapshot(proj.workspaceId);
      expect(snap.isRemote, isTrue);
      expect(snap.sshProfileId, 'ssh-proj');

      final fetched = await projects.get(proj.id);
      expect(fetched?.workspaceId, proj.workspaceId);
    });
  });
}
