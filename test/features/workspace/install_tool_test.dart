import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/attachment.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/dependency_installer.dart';
import 'package:phase/features/workspace/dependency_profiles.dart';
import 'package:phase/features/workspace/install_tool.dart';
import 'package:phase/features/workspace/runtime_mirror_config.dart';
import 'package:phase/features/workspace/runtime_release_resolver.dart';

import '../../support/async_test_helpers.dart';
import '../../support/test_database.dart';
import 'local_process_driver.dart';

class _ScriptedInstaller extends DependencyInstaller {
  _ScriptedInstaller(super.repository, super.driver, this.scripts)
    : super(mirrorRegion: RuntimeMirrorRegion.global);
  final Map<DependencyStep, String> scripts;
  @override
  String commandFor(DependencyStep step, List<DependencyProfile> profiles) =>
      scripts[step] ?? 'true';

  @override
  Future<Map<String, ManagedBinaryRelease>> resolveManagedReleases(
    List<DependencyProfile> profiles,
    RuntimeMirrorRegion region,
    RunCancellation cancellation,
    void Function(String line) onOutput, {
    required Dio dio,
  }) async => {
    for (final profile in profiles)
      profile.id: ManagedBinaryRelease(
        id: profile.id,
        version: profile.id == 'node' ? 'v26.14.0' : '0.13.13',
        url: 'http://127.0.0.1/fixture/${profile.id}',
        sha256: 'a' * 64,
      ),
  };

  @override
  Future<void> installManagedProfile({
    required DependencyProfile profile,
    required ManagedBinaryRelease release,
    required String owner,
    required String rootfs,
    required String guestCwd,
    required Directory hostScratch,
    required RunCancellation cancellation,
    required void Function(String line) onOutput,
    required Dio dio,
  }) async {
    cancellation.throwIfCancelled();
  }
}

void main() {
  late ({AppDatabase database, Directory directory}) fixture;
  late LocalProcessDriver driver;
  late WorkspaceRepository repository;
  late WorkspaceSnapshot binding;
  setUp(() async {
    fixture = createTestDatabase();
    driver = LocalProcessDriver();
    repository = WorkspaceRepository(fixture.database, fixture.directory);
    addTearDown(() async {
      await driver.dispose();
      await fixture.database.close();
      await fixture.directory.delete(recursive: true);
    });
    await Directory('${repository.filesystem.layout.rootfs}/tmp')
        .create(recursive: true);
    await repository.saveEnvironment(
      RuntimeEnvironment(
        phase: EnvironmentPhase.ready,
        rootPath: repository.filesystem.layout.rootfs,
        revision: 'fixture',
      ),
    );
    final workspace = await repository.create('会话工作区', id: 'w');
    binding = await repository.snapshot(workspace.id);
  });
  InstallTool tool({Map<DependencyStep, String> scripts = const {}}) =>
      InstallTool(
        workspace: binding,
        repository: repository,
        driver: driver,
        installer: _ScriptedInstaller(repository, driver, scripts),
      );

  test('missing environment reports environmentMissing', () async {
    const bare = InstallTool();
    final outcome = await bare.execute(
      {},
      _context('c', 'r', 't'),
      RunCancellation(),
    );
    expect(outcome.ok, isFalse);
    expect(outcome.errorCode, 'environmentMissing');
  });

  test('arguments must stay empty', () {
    expect(tool().validateArguments({}), isNull);
    expect(tool().validateArguments({'profile': 'python'}), '该工具不需要参数');
  });

  test(
    'successful install returns per-group records and output tail',
    () async {
      final outcome = await tool(
        scripts: {
          DependencyStep.verifying: 'printf "Python 3.12.3"',
          DependencyStep.installing: 'printf installing',
        },
      ).execute({}, _context('c', 'r', 't'), RunCancellation());
      expect(outcome.ok, isTrue);
      final body = jsonDecode(outcome.content) as Map<String, dynamic>;
      final profiles = (body['profiles'] as List).cast<Map<String, dynamic>>();
      expect(profiles.map((profile) => profile['id']).toList(), [
        for (final profile in DependencyProfile.all) profile.id,
      ]);
      expect(
        profiles.every((profile) => profile['version'] == 'Python 3.12.3'),
        isTrue,
      );
      expect((body['outputTail'] as List).last, '验证: Python 3.12.3');
    },
  );

  test('apt failure maps to a failed outcome with its code', () async {
    final outcome = await tool(scripts: {DependencyStep.updating: 'exit 100'})
        .execute({}, _context('c', 'r', 't'), RunCancellation());
    expect(outcome.ok, isFalse);
    expect(outcome.errorCode, 'aptUpdate');
    expect(outcome.content, contains('软件源更新失败'));
  });

  test('cancellation returns a cancelled outcome', () async {
    final cancellation = RunCancellation();
    final pending = tool(scripts: {DependencyStep.verifying: 'sleep 30'})
        .execute({}, _context('c', 'r', 't'), cancellation);
    await waitUntilCondition(
      () => driver.active.isNotEmpty,
      reason: '依赖安装工具子进程未启动',
      pollInterval: const Duration(milliseconds: 5),
    );
    cancellation.cancel();
    final outcome = await pending;
    expect(outcome.cancelled, isTrue);
    expect(outcome.ok, isFalse);
    expect(driver.active, isEmpty);
  });

  test('describeAction lists every package', () {
    final action = tool().describeAction({});
    expect(action, contains('Ubuntu fixture'));
    expect(action, contains('git、ripgrep'));
    expect(action, contains('python3、python3-pip、python3-venv'));
    expect(action, contains('uv、uvx'));
    expect(action, contains('Node.js（最新 LTS）'));
  });
}

ToolContext _context(String conversationId, String runId, String toolCallId) =>
    ToolContext(
      conversationId: conversationId,
      runId: runId,
      toolCallId: toolCallId,
      storage: _NoopStorage(),
      attachments: <Attachment>[],
    );

class _NoopStorage implements ToolStorage {
  @override
  Future<List<Attachment>> attachments(String conversationId) async => [];
  @override
  String artifactsDirectory(String conversationId) => Directory.systemTemp.path;
  @override
  Future<Attachment> registerArtifact({
    required String conversationId,
    required String path,
    required String name,
    String? sha256,
    String? extractedTextPath,
    String? extractionError,
  }) => throw UnimplementedError();
  @override
  Future<Attachment> registerBytes({
    required String conversationId,
    required String name,
    required String mimeType,
    required List<int> bytes,
  }) => throw UnimplementedError();
}
