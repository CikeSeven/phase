import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/artifact_storage.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/shell_tool.dart';
import 'package:phase/features/workspace/workspace_files.dart';

import '../../support/async_test_helpers.dart';
import '../../support/test_database.dart';
import 'local_process_driver.dart';

void main() {
  for (final scenario in [
    'stop',
    'noTimeout',
    'limit',
    'independent',
    'beforeStart',
    'empty',
    'previewBoundary',
    'largeStderr',
  ]) {
    test('real shell $scenario preserves output and closes process', () async {
      final fixture = createTestDatabase();
      final driver = LocalProcessDriver();
      addTearDown(() async {
        await driver.dispose();
        await fixture.database.close();
        await fixture.directory.delete(recursive: true);
      });
      final repository = WorkspaceRepository(
        fixture.database,
        fixture.directory,
      );
      final workspace = await repository.create('test');
      final binding = WorkspaceSnapshot(
        id: workspace.id,
        name: workspace.name,
        rootPath: workspace.rootPath,
        environmentRoot: repository.filesystem.layout.rootfs,
        environmentRevision: 'fixture',
      );
      final attachments = <Attachment>[];
      if (scenario == 'beforeStart') {
        final note = File('${fixture.directory.path}/input.txt');
        await note.writeAsString('input');
        attachments.add(
          Attachment(
            id: 'att-before-start',
            conversationId: 'c',
            kind: AttachmentKind.text,
            name: 'input.txt',
            mimeType: 'text/plain',
            size: await note.length(),
            localPath: note.path,
            createdAt: DateTime(2026),
          ),
        );
      }
      final storage = ArtifactStorage(
        root: Directory('${fixture.directory.path}/artifacts'),
        loadAttachments: (_) async => attachments,
        saveAttachment: (a) async {
          attachments.add(a);
        },
      );
      final cancel = RunCancellation();
      final tool = ShellTool(
        workspace: binding,
        driver: driver,
        files: scenario == 'beforeStart'
            ? _CancelDuringPreparation(repository, cancel)
            : WorkspaceFiles(repository),
      );
      ToolContext context(String id) => ToolContext(
        conversationId: 'c',
        runId: 'r',
        toolCallId: id,
        storage: storage,
        attachments: attachments,
      );
      await Directory('${binding.environmentRoot}/tmp').create();
      await driver.beginTask('r', 'test');
      final pending = tool.execute(
        {
          'command': switch (scenario) {
            'limit' => 'head -c 10000000 /dev/zero',
            'independent' => 'export PHASE_TRANSIENT=1; cd /tmp; printf first',
            'empty' => 'true',
            'previewBoundary' =>
              'head -c ${ShellLimits.previewBytes} /dev/zero',
            'largeStderr' =>
              'head -c ${ShellLimits.previewBytes + 1} /dev/zero >&2',
            'noTimeout' => 'sleep 1; printf done',
            _ => 'printf partial; sleep 60',
          },
        },
        context('first'),
        cancel,
      );
      if (scenario == 'stop') {
        await waitUntilCondition(
          () => driver.active.values.any(
            (process) => process.received >= 'partial'.length,
          ),
          reason: '子进程尚未产出 partial 输出',
          pollInterval: const Duration(milliseconds: 5),
        );
        cancel.cancel();
      }
      final result = await pending;
      if (scenario == 'beforeStart') {
        expect(result.cancelled, isTrue);
        expect(driver.calls, isEmpty);
        return;
      }
      final body = jsonDecode(result.content) as Map<String, dynamic>;
      expect(driver.active, isEmpty);
      if (scenario == 'stop') {
        expect(result.cancelled, isTrue);
        expect(body['stdout'], 'partial');
      }
      if (scenario == 'noTimeout') {
        // Commands no longer carry a timeout; the process runs to completion.
        expect(body['timedOut'], isFalse);
        expect(body['stdout'], 'done');
      }
      if (scenario == 'limit') {
        expect(body['outputLimitExceeded'], isTrue);
        expect(body['stdoutBytes'], ShellLimits.outputBytes);
        expect((body['stdout'] as String).length, ShellLimits.previewBytes);
        expect(
          await File(attachments.single.localPath).length(),
          ShellLimits.outputBytes,
        );
      }
      if (scenario == 'independent') {
        final next = await tool.execute(
          {
            'command':
                'printf "value=%s cwd=%s" "\${PHASE_TRANSIENT-unset}" "\$PWD"',
          },
          context('second'),
          RunCancellation(),
        );
        expect(next.content, contains('value=unset'));
        expect(next.content, contains(workspace.rootPath));
      }
      if (scenario == 'largeStderr') {
        expect(body['stdout'], isEmpty);
        expect((body['stderr'] as String).length, ShellLimits.previewBytes);
        expect(body['previewTruncated'], isTrue);
        expect(attachments.single.name, 'first-stderr.txt');
        expect(
          await File(attachments.single.localPath).readAsBytes(),
          List<int>.filled(ShellLimits.previewBytes + 1, 0),
        );
      }
      if (scenario != 'limit' && scenario != 'largeStderr') {
        expect(result.artifacts, isEmpty);
        expect(attachments, isEmpty);
        final directory = Directory(context('first').artifactsDirectory);
        expect(
          await directory.exists() ? await directory.list().toList() : [],
          isEmpty,
        );
      }
    });
  }
  test('process bridge round-trip carries only rootfs and guest cwd, without a workspace bind', () {
    final spec = LinuxProcessSpec(
      ownerId: 'owner',
      processId: 'call',
      rootfs: '/managed/environments/ubuntu/rootfs',
      executable: '/bin/sh',
      argv: ['-c', 'cd /tmp && pwd'],
      cwd: '/sessions/a',
      environment: {},
    );
    expect((spec.encode() as List), hasLength(16));
    expect(spec.usePty, isFalse);
    expect(spec.ptyRows, 24);
    expect(spec.ptyColumns, 80);
    expect(LinuxProcessSpec.decode(spec.encode()), spec);
    expect(spec.toString(), isNot(contains('workspace:')));
  });

  test(
    'raw stdin and byte chunks retain multibyte UTF-8 until decoding',
    () async {
      final directory = Directory.systemTemp.createTempSync('phase_pipes_');
      final driver = LocalProcessDriver();
      addTearDown(() async {
        await driver.dispose();
        await directory.delete(recursive: true);
      });
      await driver.beginTask('owner', 'test');
      final bytes = BytesBuilder();
      final process = await driver.start(
        LinuxProcessSpec(
          ownerId: 'owner',
          processId: 'pipes',
          rootfs: directory.path,
          executable: '/bin/sh',
          argv: ['-c', 'cat'],
          cwd: '/',
          environment: {},
          outputLimitBytes: 10000,
        ),
        (_, data) async {
          bytes.add(data);
        },
      );
      final text = utf8.encode('相月');
      for (final byte in text) {
        await process.write(Uint8List.fromList([byte]));
      }
      await process.closeInput();
      expect((await process.exited).exitCode, 0);
      expect(utf8.decode(bytes.takeBytes()), '相月');
    },
  );

  test('workspace files created by shell stay in workspace without auto-artifact copies', () async {
    final fixture = createTestDatabase();
    final driver = LocalProcessDriver();
    addTearDown(() async {
      await driver.dispose();
      await fixture.database.close();
      await fixture.directory.delete(recursive: true);
    });
    final repository = WorkspaceRepository(fixture.database, fixture.directory);
    final workspace = await repository.create('test');
    final binding = WorkspaceSnapshot(
      id: workspace.id,
      name: workspace.name,
      rootPath: workspace.rootPath,
      environmentRoot: repository.filesystem.layout.rootfs,
      environmentRevision: 'fixture',
    );
    final attachments = <Attachment>[];
    final storage = ArtifactStorage(
      root: Directory('${fixture.directory.path}/artifacts'),
      loadAttachments: (_) async => attachments,
      saveAttachment: (a) async => attachments.add(a),
    );
    final tool = ShellTool(
      workspace: binding,
      driver: driver,
      files: WorkspaceFiles(repository),
    );
    final context = ToolContext(
      conversationId: 'c',
      runId: 'r',
      toolCallId: 'create-files',
      storage: storage,
      attachments: attachments,
    );
    await driver.beginTask('r', 'test');
    final result = await tool.execute(
      {
        'command':
            'mkdir -p output; printf "hello" > output/note.txt; printf ok',
      },
      context,
      RunCancellation(),
    );
    final body = jsonDecode(result.content) as Map<String, dynamic>;
    expect(result.ok, isTrue);
    expect(body['stdout'], 'ok');
    expect(body['warning'], isNull);
    expect(result.artifacts, isEmpty);
    expect(attachments, isEmpty);
    expect(
      await File('${workspace.rootPath}/output/note.txt').readAsString(),
      'hello',
    );
    final artifactDir = Directory(context.artifactsDirectory);
    expect(
      await artifactDir.exists() ? await artifactDir.list().toList() : [],
      isEmpty,
    );
  });

  test('large workspace with over 100 files runs shell without limit warning or copies', () async {
    final fixture = createTestDatabase();
    final driver = LocalProcessDriver();
    addTearDown(() async {
      await driver.dispose();
      await fixture.database.close();
      await fixture.directory.delete(recursive: true);
    });
    final repository = WorkspaceRepository(fixture.database, fixture.directory);
    final workspace = await repository.create('large');
    for (var i = 0; i < 105; i++) {
      await File('${workspace.rootPath}/file-$i.txt').writeAsString('v$i');
    }
    final binding = WorkspaceSnapshot(
      id: workspace.id,
      name: workspace.name,
      rootPath: workspace.rootPath,
      environmentRoot: repository.filesystem.layout.rootfs,
      environmentRevision: 'fixture',
    );
    final attachments = <Attachment>[];
    final storage = ArtifactStorage(
      root: Directory('${fixture.directory.path}/artifacts'),
      loadAttachments: (_) async => attachments,
      saveAttachment: (a) async => attachments.add(a),
    );
    final tool = ShellTool(
      workspace: binding,
      driver: driver,
      files: WorkspaceFiles(repository),
    );
    await driver.beginTask('r', 'test');
    final result = await tool.execute(
      {'command': 'printf created > after.txt'},
      ToolContext(
        conversationId: 'c',
        runId: 'r',
        toolCallId: 'large-workspace',
        storage: storage,
        attachments: attachments,
      ),
      RunCancellation(),
    );
    final body = jsonDecode(result.content) as Map<String, dynamic>;
    expect(result.ok, isTrue);
    expect(body['warning'], isNull);
    expect(result.artifacts, isEmpty);
    expect(attachments, isEmpty);
    expect(
      await File('${workspace.rootPath}/after.txt').readAsString(),
      'created',
    );
  });
}

class _CancelDuringPreparation extends WorkspaceFiles {
  _CancelDuringPreparation(super.repository, this.cancellation);
  final RunCancellation cancellation;
  @override
  Future<String> importAttachment(
    Workspace workspace,
    Attachment attachment,
    RunCancellation cancellation, {
    WorkspaceSnapshot? binding,
  }) async {
    this.cancellation.cancel();
    return '';
  }
}
