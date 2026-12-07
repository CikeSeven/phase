import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/data/models/ubuntu_filesystem_layout.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/workspace_file_access.dart';

void main() {
  test('UbuntuFilesystemLayout 持久化保护 skills 目录并提供统一 guest 路径', () {
    final layout = UbuntuFilesystemLayout('/tmp/linux');
    expect(UbuntuFilesystemLayout.persistentRootNames, contains('skills'));
    expect(layout.skills, '${layout.rootfs}/skills');
    expect(
      layout.skillDirectory('my-skill'),
      '${layout.rootfs}/skills/my-skill',
    );
    expect(
      UbuntuFilesystemLayout.skillGuestPath('my-skill'),
      '/skills/my-skill',
    );
  });

  test('LocalWorkspaceFileAccess 未装 Ubuntu 时仍可直接读写 /skills/<slug>/', () async {
    final temp = await Directory.systemTemp.createTemp('phase_skill_access');
    addTearDown(() => temp.delete(recursive: true));
    final sessionDir = Directory(p.join(temp.path, 'session'))..createSync();
    final stagingDir = Directory(p.join(temp.path, 'staging'))..createSync();
    final skillsDir = Directory(p.join(temp.path, 'skills', 'demo'))
      ..createSync(recursive: true);
    await File(p.join(skillsDir.path, 'SKILL.md')).writeAsString('hello skill');

    final snapshot = WorkspaceSnapshot(
      id: 's1',
      name: 's1',
      rootPath: sessionDir.path,
      environmentRoot: null,
      environmentRevision: null,
    );
    final access = LocalWorkspaceFileAccess(
      snapshot,
      stagingDir,
      skillsRoot: p.join(temp.path, 'skills'),
    ).forTools();

    final bytes = await access.readPrefix(
      '/skills/demo/SKILL.md',
      64,
      RunCancellation(),
    );
    expect(String.fromCharCodes(bytes), 'hello skill');

    final entries = await access.list('/skills/demo', RunCancellation());
    expect(entries.map((e) => e.path), contains('/skills/demo/SKILL.md'));
  });
}
