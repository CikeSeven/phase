import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/dependency_installer.dart';
import 'package:phase/features/workspace/dependency_profiles.dart';
import 'package:phase/features/workspace/runtime_mirror_config.dart';
import 'package:phase/features/workspace/runtime_release_resolver.dart';

import '../../support/async_test_helpers.dart';
import '../../support/test_database.dart';
import 'local_process_driver.dart';

/// 覆写 commandFor 与托管二进制钩子，不触碰真实 apt 或外网。
class ScriptedDependencyInstaller extends DependencyInstaller {
  ScriptedDependencyInstaller(
    super.repository,
    super.driver,
    this.scripts, {
    super.mirrorRegion = RuntimeMirrorRegion.global,
    this.onManagedInstall,
  });

  final Map<DependencyStep, String> scripts;
  final List<String> resolvedIds = [];
  final List<String> installedManagedIds = [];
  final Future<void> Function(
    DependencyProfile profile,
    ManagedBinaryRelease release,
  )?
  onManagedInstall;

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
  }) async {
    cancellation.throwIfCancelled();
    final releases = <String, ManagedBinaryRelease>{};
    for (final profile in profiles) {
      resolvedIds.add(profile.id);
      onOutput('已选定 ${profile.label}');
      releases[profile.id] = ManagedBinaryRelease(
        id: profile.id,
        version: profile.id == 'node' ? 'v26.14.0' : '0.13.13',
        url: 'http://127.0.0.1/fixture/${profile.id}',
        sha256: 'a' * 64,
      );
    }
    return releases;
  }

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
    installedManagedIds.add(profile.id);
    onOutput('已安装 ${profile.label} ${release.version}');
    if (onManagedInstall != null) {
      await onManagedInstall!(profile, release);
    }
  }
}

void main() {
  late ({AppDatabase database, Directory directory}) fixture;
  late LocalProcessDriver driver;
  late WorkspaceRepository repository;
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
  });

  ScriptedDependencyInstaller installer({
    Map<DependencyStep, String> scripts = const {},
    RuntimeMirrorRegion? mirrorRegion = RuntimeMirrorRegion.global,
    Future<void> Function(DependencyProfile, ManagedBinaryRelease)?
    onManagedInstall,
  }) => ScriptedDependencyInstaller(
    repository,
    driver,
    scripts,
    mirrorRegion: mirrorRegion,
    onManagedInstall: onManagedInstall,
  );

  test(
    'successful run records all groups and cleans only guest scratch',
    () async {
      final steps = <DependencyStep>[];
      final run = installer(
        scripts: {
          DependencyStep.repairing: 'printf repairing',
          DependencyStep.updating: 'printf updating',
          DependencyStep.installing: 'printf installing',
          DependencyStep.verifying: 'printf "tool 1.2.3\\nextra"',
        },
      );
      final records = await run.install(RunCancellation(), (step, line) {
        steps.add(step);
      });
      final env = await repository.environment();
      expect(env.installedDependencies.keys, [
        for (final profile in DependencyProfile.all) profile.id,
      ]);
      expect(run.resolvedIds, ['uv', 'node']);
      expect(run.installedManagedIds, ['uv', 'node']);
      for (final profile in DependencyProfile.all) {
        expect(records[profile.id]?.version, 'tool 1.2.3');
        expect(env.installedDependencies[profile.id]?.version, 'tool 1.2.3');
      }
      expect(
        steps,
        containsAllInOrder([
          DependencyStep.repairing,
          DependencyStep.updating,
          DependencyStep.installing,
          DependencyStep.verifying,
        ]),
      );
      expect(driver.calls.first.rootfs, repository.filesystem.layout.rootfs);
      expect(driver.calls.first.cwd, startsWith('/tmp/phase-deps-'));
      expect(driver.calls.map((call) => call.cwd).toSet(), hasLength(1));
      expect(
        await Directory('${repository.filesystem.layout.rootfs}/tmp')
            .list()
            .isEmpty,
        isTrue,
      );
      final staging = Directory('${fixture.directory.path}/staging');
      expect(
        await staging.exists() ? await staging.list().isEmpty : true,
        isTrue,
      );
    },
  );

  test('merged install only passes APT packages to apt-get and verifies every base group', () async {
    final real = DependencyInstaller(repository, driver);
    final command = real.commandFor(
      DependencyStep.installing,
      DependencyProfile.all,
    );
    expect(command, contains('install -y'));
    expect(command, contains('-q=0'));
    expect(command, contains('Acquire::http::Timeout=30'));
    expect(command, contains('Acquire::https::Timeout=30'));
    expect(command, contains('Dpkg::Use-Pty=0'));
    for (final package in [
      'python3',
      'python3-pip',
      'python3-venv',
      'libatomic1',
      'git',
      'ripgrep',
    ]) {
      expect(command, contains(package));
    }
    // Node.js 与 uv 改由托管预编译安装器处理，不再从 Ubuntu 旧源安装 nodejs/npm。
    expect(command, isNot(contains('nodejs')));
    expect(command, isNot(contains(' npm')));
    expect(
      real.commandFor(DependencyStep.verifying, [DependencyProfile.python]),
      DependencyProfile.python.verifyCommand,
    );
    expect(
      real.commandFor(DependencyStep.verifying, [DependencyProfile.uv]),
      DependencyProfile.uv.verifyCommand,
    );
    // 修复、更新、APT 安装各一次，逐组验证四次（python、uv、node、git-tools）。
    await installer().install(RunCancellation(), (_, _) {});
    expect(driver.calls, hasLength(7));
    expect(
      driver.calls.every(
        (spec) => spec.environment['DEBIAN_FRONTEND'] == 'noninteractive',
      ),
      isTrue,
    );
  });

  test('managed-only upgrade skips dpkg and apt and syncs china package mirrors from ubuntu.sources', () async {
    final libatomic = File(
      '${repository.filesystem.layout.rootfs}/usr/lib/aarch64-linux-gnu/libatomic.so.1',
    );
    await libatomic.parent.create(recursive: true);
    await libatomic.writeAsString('fixture');
    final sources = File(
      '${repository.filesystem.layout.rootfs}/etc/apt/sources.list.d/ubuntu.sources',
    );
    await sources.parent.create(recursive: true);
    await sources.writeAsString(
      'URIs: ${RuntimeMirrorConfig.chinaAptMirror}\n',
    );

    final run = installer(
      mirrorRegion: null,
      scripts: {DependencyStep.verifying: 'printf "v26.14.0"'},
    );
    final records = await run.install(
      RunCancellation(),
      (_, _) {},
      profiles: [DependencyProfile.node, DependencyProfile.uv],
    );
    expect(run.resolvedIds, ['node', 'uv']);
    expect(run.installedManagedIds, ['node', 'uv']);
    // 跳过修复/apt update/apt install，只执行 2 次验证进程。
    expect(driver.calls, hasLength(2));
    expect(records['node']?.version, 'v26.14.0');
    expect(records['uv']?.version, 'v26.14.0');
    expect(
      await File('${repository.filesystem.layout.rootfs}/etc/npmrc')
          .readAsString(),
      contains(RuntimeMirrorConfig.chinaNpmRegistry),
    );
    expect(
      await File('${repository.filesystem.layout.rootfs}/etc/pip.conf')
          .readAsString(),
      contains(RuntimeMirrorConfig.chinaPypiSimpleMirror),
    );
    expect(
      await File('${repository.filesystem.layout.rootfs}/etc/uv/uv.toml')
          .readAsString(),
      contains(RuntimeMirrorConfig.chinaUvPythonMirror),
    );
  });

  test('managed Node install runs apt to install missing libatomic1 before switching binary', () async {
    final real = DependencyInstaller(repository, driver);
    final nodeAptCommand = real.commandFor(DependencyStep.installing, [
      DependencyProfile.node,
    ]);
    expect(nodeAptCommand, contains('libatomic1'));
    expect(nodeAptCommand, isNot(contains('nodejs')));

    final steps = <DependencyStep>[];
    final run = installer(
      scripts: {
        DependencyStep.repairing: 'printf repairing',
        DependencyStep.updating: 'printf updating',
        DependencyStep.installing: 'printf installing',
        DependencyStep.verifying: 'printf "v26.15.0"',
      },
    );
    final records = await run.install(
      RunCancellation(),
      (step, _) => steps.add(step),
      profiles: [DependencyProfile.node],
    );
    expect(run.installedManagedIds, ['node']);
    // 缺失 libatomic.so.1 时须补跑 repairing/updating/installing 再验证 node。
    expect(driver.calls, hasLength(4));
    expect(
      steps,
      containsAllInOrder([
        DependencyStep.repairing,
        DependencyStep.updating,
        DependencyStep.installing,
        DependencyStep.verifying,
      ]),
    );
    expect(records['node']?.version, 'v26.15.0');
  });

  test('repeated install keeps latest records for every group', () async {
    final first = await installer().install(RunCancellation(), (_, _) {});
    expect(first.values.every((record) => record.version == null), isTrue);
    final second = await installer(
      scripts: {DependencyStep.verifying: 'printf "tool 2.0.0"'},
    ).install(RunCancellation(), (_, _) {});
    final env = await repository.environment();
    expect(env.installedDependencies.keys, [
      for (final profile in DependencyProfile.all) profile.id,
    ]);
    for (final record in second.values) {
      expect(record.version, 'tool 2.0.0');
    }
  });

  test('cancel keeps previous records and throws', () async {
    await repository.saveEnvironment(
      (await repository.environment()).withDependencies(
        DependencyProfile.gitTools.id,
        InstalledDependency(
          installedAt: DateTime.fromMillisecondsSinceEpoch(0),
          version: 'git version 2.43.0',
        ),
      ),
    );
    final cancellation = RunCancellation();
    final pending = installer(scripts: {DependencyStep.verifying: 'sleep 30'})
        .install(cancellation, (_, _) {});
    await waitUntilCondition(
      () => driver.active.isNotEmpty,
      reason: '依赖安装子进程未启动',
      pollInterval: const Duration(milliseconds: 5),
    );
    cancellation.cancel();
    await expectLater(pending, throwsA(isA<ToolCancelled>()));
    final env = await repository.environment();
    expect(env.installedDependencies['python'], isNull);
    expect(env.installedDependencies['uv'], isNull);
    expect(env.installedDependencies['node'], isNull);
    expect(
      env.installedDependencies['git-tools']?.version,
      'git version 2.43.0',
    );
    expect(driver.active, isEmpty);
  });

  test('apt update failure keeps previous records', () async {
    final result = installer(scripts: {DependencyStep.updating: 'exit 100'})
        .install(RunCancellation(), (_, _) {});
    await expectLater(
      result,
      throwsA(
        isA<WorkspaceFailure>().having(
          (error) => error.code,
          'code',
          'aptUpdate',
        ),
      ),
    );
    expect((await repository.environment()).installedDependencies, isEmpty);
  });

  test('install step failure keeps previous records', () async {
    final result = installer(scripts: {DependencyStep.installing: 'exit 100'})
        .install(RunCancellation(), (_, _) {});
    await expectLater(
      result,
      throwsA(
        isA<WorkspaceFailure>().having(
          (error) => error.code,
          'code',
          'aptInstall',
        ),
      ),
    );
  });

  test('managed binary install failure preserves existing records', () async {
    await repository.saveEnvironment(
      (await repository.environment()).withDependencies(
        DependencyProfile.node.id,
        InstalledDependency(
          installedAt: DateTime.fromMillisecondsSinceEpoch(0),
          version: 'v18.19.1',
        ),
      ),
    );
    final run = installer(
      onManagedInstall: (profile, _) async {
        if (profile.id == 'node') {
          throw const WorkspaceFailure('digestMismatch', 'Node 校验失败');
        }
      },
    );
    await expectLater(
      run.install(RunCancellation(), (_, _) {}),
      throwsA(
        isA<WorkspaceFailure>().having((e) => e.code, 'code', 'digestMismatch'),
      ),
    );
    final env = await repository.environment();
    expect(env.installedDependencies['node']?.version, 'v18.19.1');
    expect(env.installedDependencies['uv'], isNull);
  });

  test('verify failure reports without recording version', () async {
    final result = installer(scripts: {DependencyStep.verifying: 'exit 3'})
        .install(RunCancellation(), (_, _) {});
    await expectLater(
      result,
      throwsA(
        isA<WorkspaceFailure>().having(
          (error) => error.code,
          'code',
          'verifyFailed',
        ),
      ),
    );
    expect((await repository.environment()).installedDependencies, isEmpty);
  });

  test('dpkg repair failure degrades to a warning and continues', () async {
    final lines = <String>[];
    final records =
        await installer(
          scripts: {
            DependencyStep.repairing: 'exit 1',
            DependencyStep.verifying: 'printf "Python 3.12.3"',
          },
        ).install(RunCancellation(), (_, line) {
          lines.add(line);
        });
    expect(records[DependencyProfile.python.id]?.version, 'Python 3.12.3');
    expect(lines, contains('警告：dpkg 修复未完全成功，继续尝试安装'));
  });

  test('carriage returns split into lines like newlines', () async {
    final lines = <String>[];
    await installer(scripts: {DependencyStep.installing: 'printf "a\\rb\\nc"'})
        .install(RunCancellation(), (_, line) {
          lines.add(line);
        });
    expect(lines, containsAll(['a', 'b', 'c']));
  });

  test(
    'silent steps are announced before launch and can be cancelled',
    () async {
      final cancellation = RunCancellation();
      final steps = <DependencyStep>[];
      await expectLater(
        installer().install(cancellation, (step, _) {
          steps.add(step);
          if (step == DependencyStep.updating) cancellation.cancel();
        }),
        throwsA(isA<ToolCancelled>()),
      );
      expect(steps, [DependencyStep.repairing, DependencyStep.updating]);
      expect(driver.calls, hasLength(1));
      expect(driver.active, isEmpty);
    },
  );

  test(
    'stdout UTF-8 fragments and stderr never mix into recorded versions',
    () async {
      final lines = <String>[];
      final records = await installer(
        scripts: {
          DependencyStep.verifying: r'''printf '\346'; sleep 0.02; printf 'warning\n' >&2; printf '\234\210相 1.2\n'; printf trailing >&2''',
        },
      ).install(RunCancellation(), (_, line) => lines.add(line));
      expect(
        records.values.every((record) => record.version == '月相 1.2'),
        isTrue,
      );
      expect(lines, containsAll(['warning', 'trailing', '月相 1.2']));
    },
  );

  test(
    'dependency change and environment change are mutually exclusive',
    () async {
      repository.beginDependencyChange();
      expect(
        () => repository.beginEnvironmentChange(),
        throwsA(isA<OperationFailure>()),
      );
      repository.endDependencyChange();
      repository.beginEnvironmentChange();
      expect(
        () => repository.beginDependencyChange(),
        throwsA(isA<OperationFailure>()),
      );
      repository.endEnvironmentChange();
    },
  );

  test('missing environment fails before creating a task', () async {
    await repository.saveEnvironment(
      const RuntimeEnvironment(phase: EnvironmentPhase.failed),
    );
    final result = installer().install(RunCancellation(), (_, _) {});
    await expectLater(
      result,
      throwsA(
        isA<WorkspaceFailure>().having(
          (error) => error.code,
          'code',
          'environmentMissing',
        ),
      ),
    );
    expect(driver.owners, isEmpty);
  });
}
