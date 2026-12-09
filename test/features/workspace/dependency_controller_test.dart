import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/data/models/workspace.dart';
import 'package:phase/data/repositories/workspace_repository.dart';
import 'package:phase/features/workspace/dependency_controller.dart';
import 'package:phase/features/workspace/dependency_profiles.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/process_driver.dart';
import 'package:phase/features/workspace/runtime_mirror_config.dart';
import 'package:phase/features/workspace/runtime_release_resolver.dart';

import '../../support/test_database.dart';
import 'local_process_driver.dart';

void main() {
  test(
    'more than five apt lines keep the newest output; cancellation retains it',
    () async {
      final fixture = createTestDatabase();
      final repository = WorkspaceRepository(
        fixture.database,
        fixture.directory,
      );
      final driver = _AptOutputDriver();
      final container = ProviderContainer(
        overrides: [
          workspaceRepositoryProvider.overrideWith((_) async => repository),
          processDriverProvider.overrideWith((_) => driver),
        ],
      );
      addTearDown(() async {
        container.dispose();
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
      final output = Completer<void>();
      container.listen(dependencyControllerProvider, (_, state) {
        if (state.logTail.contains('Get: 9') && !output.isCompleted) {
          output.complete();
        }
      });
      final controller = container.read(dependencyControllerProvider.notifier);
      final pending = controller.install();
      await output.future.timeout(const Duration(seconds: 5));
      final state = container.read(dependencyControllerProvider);
      expect(state.step, DependencyStep.updating);
      expect(state.logTail, ['Get: 5', 'Get: 6', 'Get: 7', 'Get: 8', 'Get: 9']);
      expect(state.stepStartedAt, isNotNull);
      expect(state.lastOutputAt, isNotNull);
      controller.cancel();
      await pending;
      final stopped = container.read(dependencyControllerProvider);
      expect(stopped.busy, isFalse);
      expect(stopped.failed, isTrue);
      expect(stopped.step, DependencyStep.updating);
      expect(stopped.logTail, state.logTail);
      expect(driver.owners, isEmpty);
    },
  );

  test('RuntimeUpdatesController checks Node LTS and uv versions, reports errors, and clears state', () async {
    final fixture = createTestDatabase();
    final repository = WorkspaceRepository(fixture.database, fixture.directory);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final dio = Dio();
    var failRequests = false;
    server.listen((req) async {
      if (failRequests) {
        req.response.statusCode = HttpStatus.serviceUnavailable;
      } else if (req.uri.path == '/node/index.json') {
        req.response.write(
          jsonEncode([
            {
              'version': 'v26.14.0',
              'lts': 'Lithium',
              'files': ['linux-arm64'],
            },
          ]),
        );
      } else if (req.uri.path == '/node/v26.14.0/SHASUMS256.txt') {
        req.response.write('${'a' * 64}  node-v26.14.0-linux-arm64.tar.gz\n');
      } else if (req.uri.path == '/pypi/uv/') {
        req.response.write(
          '<a href="/uv-0.13.13-py3-none-manylinux_2_17_aarch64.whl#sha256=${'b' * 64}">uv</a>',
        );
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    final container = ProviderContainer(
      overrides: [
        workspaceRepositoryProvider.overrideWith((_) async => repository),
      ],
    );
    addTearDown(() async {
      container.dispose();
      dio.close(force: true);
      await server.close(force: true);
      await fixture.database.close();
      await fixture.directory.delete(recursive: true);
    });

    final notifier = container.read(runtimeUpdatesControllerProvider.notifier);
    final base = 'http://127.0.0.1:${server.port}';
    final resolver = RuntimeReleaseResolver(
      dio,
      nodeBaseUrls: ['$base/node'],
      pypiSimpleUrls: ['$base/pypi'],
      enableFallbackManifest: false,
    );

    // 环境未就绪时明确报错。
    await notifier.checkForUpdates(
      dio: dio,
      resolver: resolver,
      mirrorRegion: RuntimeMirrorRegion.global,
    );
    expect(
      container.read(runtimeUpdatesControllerProvider).error,
      contains('Ubuntu 环境未就绪'),
    );

    // 环境就绪后成功获取最新版本并识别可更新项。
    await Directory(repository.filesystem.layout.rootfs)
        .create(recursive: true);
    await repository.saveEnvironment(
      RuntimeEnvironment(
        phase: EnvironmentPhase.ready,
        rootPath: repository.filesystem.layout.rootfs,
        revision: '24.04.5-arm64',
      ),
    );
    await notifier.checkForUpdates(
      dio: dio,
      resolver: resolver,
      mirrorRegion: RuntimeMirrorRegion.global,
    );
    final ok = container.read(runtimeUpdatesControllerProvider);
    expect(ok.checking, isFalse);
    expect(ok.error, isNull);
    expect(ok.checkedAt, isNotNull);
    expect(ok.availableVersions, {'node': 'v26.14.0', 'uv': '0.13.13'});
    expect(
      ok.isProfileUpgradable(DependencyProfile.node, {
        'node': InstalledDependency(
          installedAt: DateTime.utc(2026),
          version: 'v18.19.1',
        ),
      }),
      isTrue,
    );

    // 远端不可用时记录错误且不丢失之前已知版本。
    failRequests = true;
    await notifier.checkForUpdates(
      dio: dio,
      resolver: resolver,
      mirrorRegion: RuntimeMirrorRegion.global,
    );
    final failed = container.read(runtimeUpdatesControllerProvider);
    expect(failed.error, isNotNull);
    expect(failed.availableVersions, {'node': 'v26.14.0', 'uv': '0.13.13'});

    notifier.clear();
    final cleared = container.read(runtimeUpdatesControllerProvider);
    expect(cleared.availableVersions, isEmpty);
    expect(cleared.checkedAt, isNull);
    expect(cleared.error, isNull);
  });
}

class _AptOutputDriver extends LocalProcessDriver {
  @override
  Future<LinuxProcess> start(
    LinuxProcessSpec spec,
    Future<void> Function(bool, Uint8List) onBytes,
  ) {
    spec.argv = [
      '-c',
      calls.isEmpty
          ? 'true'
          : r'for i in 1 2 3 4 5 6 7 8 9; do echo "Get: $i"; done; sleep 30',
    ];
    return super.start(spec, onBytes);
  }
}
