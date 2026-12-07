import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/data/datasources/local/app_database.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/dependency_installer.dart';
import 'package:phase/features/workspace/dependency_profiles.dart';

import '../../support/async_test_helpers.dart';
import '../../support/test_database.dart';
import 'local_process_driver.dart';

/// 覆写 commandFor 注入本地可运行的假命令，不触碰真实 apt。
class ScriptedDependencyInstaller extends DependencyInstaller {
  ScriptedDependencyInstaller(super.repository, super.driver, this.scripts);
  final Map<DependencyStep, String> scripts;
  @override
  String commandFor(DependencyStep step, List<DependencyProfile> profiles) =>
      scripts[step] ?? 'true';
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
  DependencyInstaller installer({
    Map<DependencyStep, String> scripts = const {},
  }) => ScriptedDependencyInstaller(repository, driver, scripts);

  test(
    'successful run records all groups and cleans only guest scratch',
    () async {
      final steps = <DependencyStep>[];
      final records =
          await installer(
            scripts: {
              DependencyStep.repairing: 'printf repairing',
              DependencyStep.updating: 'printf updating',
              DependencyStep.installing: 'printf installing',
              DependencyStep.verifying: 'printf "tool 1.2.3\\nextra"',
            },
          ).install(RunCancellation(), (step, line) {
            steps.add(step);
          });
      final env = await repository.environment();
      expect(env.installedDependencies.keys, [
        for (final profile in DependencyProfile.all) profile.id,
      ]);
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

  test(
    'merged install issues one apt command and one verify process per group',
    () async {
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
      for (final package in DependencyProfile.all.expand(
        (profile) => profile.packages,
      )) {
        expect(command, contains(package));
      }
      expect(
        real.commandFor(DependencyStep.verifying, [DependencyProfile.python]),
        DependencyProfile.python.verifyCommand,
      );
      // 脚本把每步替换为一个进程：修复、更新、安装各一次，验证按组三次。
      await installer().install(RunCancellation(), (_, _) {});
      expect(driver.calls, hasLength(6));
      expect(
        driver.calls.every(
          (spec) => spec.environment['DEBIAN_FRONTEND'] == 'noninteractive',
        ),
        isTrue,
      );
    },
  );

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
