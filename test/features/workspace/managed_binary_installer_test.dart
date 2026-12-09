import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phase/core/error/failure.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/managed_binary_installer.dart';
import 'package:phase/features/workspace/process_api.g.dart';
import 'package:phase/features/workspace/process_driver.dart';
import 'package:phase/features/workspace/runtime_release_resolver.dart';

import 'local_process_driver.dart';

/// 宿主机进程驱动：把 guest `/tmp` 映射到 `rootfs/tmp`，同时避免对已展开的宿主机前缀二次拼接。
/// 同步模拟 Android `LinuxProcessHost.setModes` 仅放行 `<linux_root>/staging/` 的约束，
/// 防止对 `rootfs` 内路径误调用 `setModes` 而在真机抛出 `IllegalArgumentException`。
class _HostPrefixDriver extends LocalProcessDriver {
  final setModesCalls = <List<String>>[];

  @override
  Future<void> setModes(List<String> paths, List<int> modes) async {
    setModesCalls.add(List<String>.from(paths));
    throw const WorkspaceFailure(
      'processUnavailable',
      'Linux 进程操作失败，请检查工作区运行环境后重试',
    );
  }

  @override
  Future<LinuxProcess> start(
    LinuxProcessSpec spec,
    Future<void> Function(bool, Uint8List) onBytes,
  ) async {
    if (!owners.contains(spec.ownerId)) {
      throw StateError('owner not registered');
    }
    calls.add(spec);
    final mappedArgv = spec.argv.map((arg) {
      // 仅把纯 guest 路径 `/tmp/phase-deps-...` 映射为宿主机路径，已带 rootfs 前缀的不重复拼接。
      return arg.replaceAll(
        "'/tmp/phase-deps-test/",
        "'${p.join(spec.rootfs, 'tmp', 'phase-deps-test')}/",
      );
    }).toList();
    final process = await Process.start(
      '/usr/bin/setsid',
      [spec.executable, ...mappedArgv],
      workingDirectory: p.join(spec.rootfs, spec.cwd.substring(1)),
      environment: {'PATH': '/usr/bin:/bin', ...spec.environment},
      includeParentEnvironment: false,
    );
    final handle = LocalProcess(spec, process, onBytes);
    active[spec.processId] = handle;
    unawaited(handle.run().whenComplete(() => active.remove(spec.processId)));
    return handle;
  }
}

void main() {
  late Directory rootfs;
  late Directory scratch;
  late String prefix;
  late _HostPrefixDriver driver;
  late HttpServer server;
  late Dio dio;
  late Map<String, List<int>> payloads;
  String? idlePath;
  Completer<void>? idleHit;

  setUp(() async {
    rootfs = await Directory.systemTemp.createTemp('phase-managed-bin-');
    scratch = await Directory(p.join(rootfs.path, 'tmp', 'phase-deps-test'))
        .create(recursive: true);
    prefix = p.join(rootfs.path, 'usr', 'local');
    driver = _HostPrefixDriver();
    await driver.beginTask('owner-test', 'test');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    dio = Dio();
    payloads = {};
    idlePath = null;
    idleHit = null;

    server.listen((request) async {
      final path = request.uri.path;
      if (idlePath == path) {
        request.response.headers.set(HttpHeaders.contentLengthHeader, '1024');
        request.response.write('x');
        await request.response.flush();
        idleHit?.complete();
        return;
      }
      final body = payloads[path];
      if (body == null) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else {
        request.response.headers.set(
          HttpHeaders.contentLengthHeader,
          body.length.toString(),
        );
        request.response.add(body);
      }
      await request.response.close();
    });

    addTearDown(() async {
      dio.close(force: true);
      await server.close(force: true);
      await driver.dispose();
      if (await rootfs.exists()) await rootfs.delete(recursive: true);
    });
  });

  ManagedBinaryInstaller createInstaller() => ManagedBinaryInstaller(
    driver,
    dio,
    guestPrefix: prefix,
    hostRootPrefix: prefix,
  );

  List<int> buildNodeTarGz(String version, {bool includeCorepack = true}) {
    final top = 'node-$version-linux-arm64';
    final archive = Archive();
    ArchiveFile executable(String name, String content) =>
        ArchiveFile.string(name, content)..mode = 0x1ed;

    archive
      ..add(executable('$top/bin/node', '#!/bin/sh\necho "$version"\n'))
      ..add(executable('$top/bin/npm', '#!/bin/sh\necho "11.0.0"\n'))
      ..add(executable('$top/bin/npx', '#!/bin/sh\necho "npx-$version"\n'));
    if (includeCorepack) {
      archive.add(
        executable('$top/bin/corepack', '#!/bin/sh\necho "corepack"\n'),
      );
    }
    return gzip.encode(TarEncoder().encode(archive));
  }

  List<int> buildUvWheel(String version, {bool includeUvx = true}) {
    final archive = Archive()
      ..add(
        ArchiveFile.string(
          'uv-$version.data/scripts/uv',
          '#!/bin/sh\necho "uv $version"\n',
        ),
      );
    if (includeUvx) {
      archive.add(
        ArchiveFile.string(
          'uv-$version.data/scripts/uvx',
          '#!/bin/sh\necho "uvx $version"\n',
        ),
      );
    }
    return ZipEncoder().encode(archive);
  }

  test('installs Node LTS, upgrades atomically, cleans old version, and keeps old on checksum failure', () async {
    final v24Bytes = buildNodeTarGz('v24.10.0', includeCorepack: true);
    final v26Bytes = buildNodeTarGz('v26.14.0', includeCorepack: false);
    payloads['/node-v24.tar.gz'] = v24Bytes;
    payloads['/node-v26.tar.gz'] = v26Bytes;

    final baseUrl = 'http://127.0.0.1:${server.port}';
    final installer = createInstaller();

    // 初次安装 v24.10.0（含备用源降级验证：主源 503，回退到有效地址）。
    final logs = <String>[];
    await installer.installNode(
      release: ManagedBinaryRelease(
        id: 'node',
        version: 'v24.10.0',
        url: '$baseUrl/node-missing.tar.gz',
        fallbackUrls: ['$baseUrl/node-v24.tar.gz'],
        sha256: sha256.convert(v24Bytes).toString(),
      ),
      owner: 'owner-test',
      rootfs: rootfs.path,
      guestCwd: '/tmp/phase-deps-test',
      hostScratch: scratch,
      cancellation: RunCancellation(),
      onOutput: logs.add,
    );

    final nodeBin = p.join(prefix, 'bin', 'node');
    final corepackBin = p.join(prefix, 'bin', 'corepack');
    final nodeBase = Directory(p.join(prefix, 'lib', 'nodejs'));
    final nodeVersionDir = Directory(p.join(nodeBase.path, 'v24.10.0'));
    expect(nodeBase.statSync().mode & 0x1ff, 0x1ed);
    expect(nodeVersionDir.statSync().mode & 0x1ff, 0x1ed);
    expect(
      (await Process.run(nodeBin, ['--version'])).stdout.toString().trim(),
      'v24.10.0',
    );
    expect(await Link(corepackBin).exists(), isTrue);
    expect(
      await Link(p.join(prefix, 'lib', 'nodejs', 'v24.10.0', 'etc', 'npmrc'))
          .target(),
      '/etc/npmrc',
    );
    expect(logs.any((l) => l.contains('备用源')), isTrue);

    // 升级到 v26.14.0（不含 corepack）：旧版目录与悬空 corepack 软链应被清理。
    await installer.installNode(
      release: ManagedBinaryRelease(
        id: 'node',
        version: 'v26.14.0',
        url: '$baseUrl/node-v26.tar.gz',
        sha256: sha256.convert(v26Bytes).toString(),
      ),
      owner: 'owner-test',
      rootfs: rootfs.path,
      guestCwd: '/tmp/phase-deps-test',
      hostScratch: scratch,
      cancellation: RunCancellation(),
      onOutput: (_) {},
    );

    expect(
      (await Process.run(nodeBin, ['--version'])).stdout.toString().trim(),
      'v26.14.0',
    );
    expect(
      await Directory(p.join(prefix, 'lib', 'nodejs', 'v24.10.0')).exists(),
      isFalse,
    );
    expect(await Link(corepackBin).exists(), isFalse);

    // 校验失败时中止安装并完整保留现有 v26.14.0。
    await expectLater(
      installer.installNode(
        release: ManagedBinaryRelease(
          id: 'node',
          version: 'v26.15.0',
          url: '$baseUrl/node-v26.tar.gz',
          sha256: '0' * 64,
        ),
        owner: 'owner-test',
        rootfs: rootfs.path,
        guestCwd: '/tmp/phase-deps-test',
        hostScratch: scratch,
        cancellation: RunCancellation(),
        onOutput: (_) {},
      ),
      throwsA(
        isA<WorkspaceFailure>().having((e) => e.code, 'code', 'digestMismatch'),
      ),
    );
    expect(
      (await Process.run(nodeBin, ['--version'])).stdout.toString().trim(),
      'v26.14.0',
    );
  });

  test('installs uv/uvx from wheel, upgrades cleanly, and preserves old version on invalid wheel', () async {
    final v12Bytes = buildUvWheel('0.12.0');
    final v13Bytes = buildUvWheel('0.13.13');
    final badWheelBytes = buildUvWheel('0.14.0', includeUvx: false);
    payloads['/uv-0.12.0.whl'] = v12Bytes;
    payloads['/uv-0.13.13.whl'] = v13Bytes;
    payloads['/uv-0.14.0.whl'] = badWheelBytes;

    final baseUrl = 'http://127.0.0.1:${server.port}';
    final installer = createInstaller();

    await installer.installUv(
      release: ManagedBinaryRelease(
        id: 'uv',
        version: '0.12.0',
        url: '$baseUrl/uv-0.12.0.whl',
        sha256: sha256.convert(v12Bytes).toString(),
      ),
      owner: 'owner-test',
      rootfs: rootfs.path,
      guestCwd: '/tmp/phase-deps-test',
      hostScratch: scratch,
      cancellation: RunCancellation(),
      onOutput: (_) {},
    );

    final uvBin = p.join(prefix, 'bin', 'uv');
    final uvxBin = p.join(prefix, 'bin', 'uvx');
    final uvBase = Directory(p.join(prefix, 'lib', 'uv'));
    final uvVersionDir = Directory(p.join(uvBase.path, '0.12.0'));
    expect(driver.setModesCalls, isEmpty);
    expect(uvBase.statSync().mode & 0x1ff, 0x1ed);
    expect(uvVersionDir.statSync().mode & 0x1ff, 0x1ed);
    expect(
      File(p.join(uvVersionDir.path, 'uv')).statSync().mode & 0x1ff,
      0x1ed,
    );
    expect(
      File(p.join(uvVersionDir.path, 'uvx')).statSync().mode & 0x1ff,
      0x1ed,
    );
    expect(
      (await Process.run(uvBin, ['--version'])).stdout.toString().trim(),
      'uv 0.12.0',
    );
    expect(
      (await Process.run(uvxBin, ['--version'])).stdout.toString().trim(),
      'uvx 0.12.0',
    );

    // 升级到 0.13.13 并清理 0.12.0。
    await installer.installUv(
      release: ManagedBinaryRelease(
        id: 'uv',
        version: '0.13.13',
        url: '$baseUrl/uv-0.13.13.whl',
        sha256: sha256.convert(v13Bytes).toString(),
      ),
      owner: 'owner-test',
      rootfs: rootfs.path,
      guestCwd: '/tmp/phase-deps-test',
      hostScratch: scratch,
      cancellation: RunCancellation(),
      onOutput: (_) {},
    );
    expect(
      (await Process.run(uvBin, ['--version'])).stdout.toString().trim(),
      'uv 0.13.13',
    );
    expect(
      await Directory(p.join(prefix, 'lib', 'uv', '0.12.0')).exists(),
      isFalse,
    );

    // 缺失 uvx 的畸形 wheel 应拒绝并保留 0.13.13。
    await expectLater(
      installer.installUv(
        release: ManagedBinaryRelease(
          id: 'uv',
          version: '0.14.0',
          url: '$baseUrl/uv-0.14.0.whl',
          sha256: sha256.convert(badWheelBytes).toString(),
        ),
        owner: 'owner-test',
        rootfs: rootfs.path,
        guestCwd: '/tmp/phase-deps-test',
        hostScratch: scratch,
        cancellation: RunCancellation(),
        onOutput: (_) {},
      ),
      throwsA(
        isA<WorkspaceFailure>().having((e) => e.code, 'code', 'archiveInvalid'),
      ),
    );
    expect(
      (await Process.run(uvBin, ['--version'])).stdout.toString().trim(),
      'uv 0.13.13',
    );
  });

  test('cancelling an active binary download throws ToolCancelled and cleans archive', () async {
    idlePath = '/node-slow.tar.gz';
    idleHit = Completer<void>();
    final cancellation = RunCancellation();
    final pending = createInstaller().installNode(
      release: ManagedBinaryRelease(
        id: 'node',
        version: 'v26.14.0',
        url: 'http://127.0.0.1:${server.port}/node-slow.tar.gz',
        sha256: 'a' * 64,
      ),
      owner: 'owner-test',
      rootfs: rootfs.path,
      guestCwd: '/tmp/phase-deps-test',
      hostScratch: scratch,
      cancellation: cancellation,
      onOutput: (_) {},
    );
    await idleHit!.future.timeout(const Duration(seconds: 5));
    cancellation.cancel();
    await expectLater(pending, throwsA(isA<ToolCancelled>()));
    expect(
      await File(p.join(scratch.path, 'node-v26.14.0.tar.gz')).exists(),
      isFalse,
    );
  });
}
