import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/error/failure.dart';
import 'package:phase/features/tools/tool.dart';
import 'package:phase/features/workspace/runtime_mirror_config.dart';
import 'package:phase/features/workspace/runtime_release_resolver.dart';

void main() {
  group('SemVer and RuntimeVersionPolicy', () {
    test(
      'parses versions from diverse command outputs and compares properly',
      () {
        expect(SemVer.tryParse('v26.14.0'), const SemVer(26, 14, 0));
        expect(SemVer.tryParse('uv 0.13.13'), const SemVer(0, 13, 13));
        expect(SemVer.tryParse('Python 3.12.3'), const SemVer(3, 12, 3));
        expect(SemVer.tryParse('git version 2.43.0'), const SemVer(2, 43, 0));
        expect(SemVer.tryParse('Node.js 1.0'), isNull);
        expect(const SemVer(0, 13, 13) > const SemVer(0, 9, 9), isTrue);
        expect(const SemVer(26, 14, 0) > const SemVer(24, 11, 2), isTrue);
      },
    );

    test('detects available updates and legacy Node versions', () {
      expect(
        RuntimeVersionPolicy.isUpdateAvailable('v18.19.1', 'v26.14.0'),
        isTrue,
      );
      expect(
        RuntimeVersionPolicy.isUpdateAvailable('v26.14.0', 'v26.14.0'),
        isFalse,
      );
      expect(
        RuntimeVersionPolicy.isUpdateAvailable('uv 0.9.9', '0.13.13'),
        isTrue,
      );
      expect(
        RuntimeVersionPolicy.isUpdateAvailable('uv 0.13.13', '0.13.13'),
        isFalse,
      );
      expect(RuntimeVersionPolicy.isLegacyNodeVersion('v18.19.1'), isTrue);
      expect(RuntimeVersionPolicy.isLegacyNodeVersion('v20.18.0'), isTrue);
      expect(RuntimeVersionPolicy.isLegacyNodeVersion('v22.14.0'), isFalse);
      expect(RuntimeVersionPolicy.isLegacyNodeVersion('v26.14.0'), isFalse);
    });
  });

  group('RuntimeMirrorConfig', () {
    late Directory rootfs;
    setUp(() async {
      rootfs = await Directory.systemTemp.createTemp('phase-mirror-test-');
      addTearDown(() async {
        if (await rootfs.exists()) await rootfs.delete(recursive: true);
      });
    });

    test(
      'writes managed china mirror files and preserves user-edited files',
      () async {
        final userNpmrc = File('${rootfs.path}/etc/npmrc');
        await userNpmrc.parent.create(recursive: true);
        await userNpmrc.writeAsString('registry=https://custom.example/\n');

        await RuntimeMirrorConfig.ensurePackageManagerMirrors(
          rootfs,
          RuntimeMirrorRegion.china,
        );

        expect(
          await File('${rootfs.path}/etc/pip.conf').readAsString(),
          contains(RuntimeMirrorConfig.chinaPypiSimpleMirror),
        );
        final uvToml = await File('${rootfs.path}/etc/uv/uv.toml')
            .readAsString();
        expect(uvToml, contains(RuntimeMirrorConfig.chinaPypiSimpleMirror));
        expect(uvToml, contains(RuntimeMirrorConfig.chinaUvPythonMirror));
        // 用户自定义的 /etc/npmrc 不应被覆盖。
        expect(
          await userNpmrc.readAsString(),
          'registry=https://custom.example/\n',
        );

        // 切换回 global 时仅删除带托管头的文件，保留用户自定义文件。
        await RuntimeMirrorConfig.ensurePackageManagerMirrors(
          rootfs,
          RuntimeMirrorRegion.global,
        );
        expect(await File('${rootfs.path}/etc/pip.conf').exists(), isFalse);
        expect(await File('${rootfs.path}/etc/uv/uv.toml').exists(), isFalse);
        expect(await userNpmrc.exists(), isTrue);
      },
    );

    test(
      'resolves region from existing ubuntu.sources without probing network',
      () async {
        final sources = File(
          '${rootfs.path}/etc/apt/sources.list.d/ubuntu.sources',
        );
        await sources.parent.create(recursive: true);
        await sources.writeAsString(
          'URIs: ${RuntimeMirrorConfig.chinaAptMirror}\n',
        );

        final dio = Dio();
        addTearDown(() => dio.close(force: true));
        final region = await RuntimeMirrorConfig.resolveRegionForRootfs(
          rootfs,
          dio,
          traceUrl: 'http://127.0.0.1:1/unreachable',
        );
        expect(region, RuntimeMirrorRegion.china);
      },
    );
  });

  group('RuntimeReleaseResolver parsing and HTTP resolution', () {
    test('parseLatestNodeLts picks highest ARM64 LTS ignoring non-LTS and missing arch', () {
      final json = jsonEncode([
        {
          'version': 'v27.1.0',
          'lts': false,
          'files': ['linux-arm64'],
        },
        {
          'version': 'v26.15.0',
          'lts': 'Lithium',
          'files': ['linux-x64'],
        },
        {
          'version': 'v24.11.0',
          'lts': 'Krypton',
          'files': ['linux-arm64'],
        },
        {
          'version': 'v26.14.0',
          'lts': 'Lithium',
          'files': ['linux-arm64', 'linux-x64'],
        },
      ]);
      final parsed = RuntimeReleaseResolver.parseLatestNodeLts(json);
      expect(parsed, isNotNull);
      expect(parsed!.version, 'v26.14.0');
      expect(parsed.ltsCodename, 'Lithium');

      const shasums = '''
aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  node-v26.14.0-linux-x64.tar.gz
BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB  node-v26.14.0-linux-arm64.tar.gz
''';
      expect(
        RuntimeReleaseResolver.parseNodeSha256(
          shasums,
          'node-v26.14.0-linux-arm64.tar.gz',
        ),
        'b' * 64,
      );
    });

    test('parseLatestUvWheel compares SemVer instead of lexicographic order and prefers manylinux_2_17', () {
      final shaOld = '1' * 64;
      final sha228 = '2' * 64;
      final sha217 = '3' * 64;
      final html =
          '''
<html><body>
<a href="../../packages/aa/uv-0.13.13-py3-none-manylinux_2_28_aarch64.whl#sha256=$sha228">a</a>
<a href="../../packages/bb/uv-0.13.13-py3-none-manylinux2014_aarch64.manylinux_2_17_aarch64.musllinux_1_1_aarch64.whl#sha256=$sha217">b</a>
<a href="../../packages/cc/uv-0.9.9-py3-none-manylinux_2_17_aarch64.whl#sha256=$shaOld">c</a>
<a href="../../packages/dd/uv-0.14.0rc1-py3-none-manylinux_2_17_aarch64.whl#sha256=$shaOld">d</a>
</body></html>
''';
      final parsed = RuntimeReleaseResolver.parseLatestUvWheel(
        html,
        Uri.parse('https://pypi.tuna.tsinghua.edu.cn/simple/uv/'),
      );
      expect(parsed, isNotNull);
      expect(parsed!.version, '0.13.13');
      expect(parsed.sha256, sha217);
      expect(
        parsed.url,
        'https://pypi.tuna.tsinghua.edu.cn/packages/bb/'
        'uv-0.13.13-py3-none-manylinux2014_aarch64.manylinux_2_17_aarch64.musllinux_1_1_aarch64.whl',
      );
    });

    test('resolves Node LTS and uv from mirrors with primary-to-backup fallback', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final dio = Dio();
      addTearDown(() async {
        dio.close(force: true);
        await server.close(force: true);
      });

      final nodeSha = 'a' * 64;
      final uvSha = 'c' * 64;
      String? seenPypiUa;

      server.listen((req) async {
        final path = req.uri.path;
        if (path.startsWith('/node-bad/')) {
          req.response.statusCode = HttpStatus.serviceUnavailable;
        } else if (path == '/node-ok/index.json') {
          req.response.write(
            jsonEncode([
              {
                'version': 'v26.14.0',
                'lts': 'Lithium',
                'files': ['linux-arm64'],
              },
            ]),
          );
        } else if (path == '/node-ok/v26.14.0/SHASUMS256.txt') {
          req.response.write('$nodeSha  node-v26.14.0-linux-arm64.tar.gz\n');
        } else if (path == '/pypi-bad/uv/') {
          req.response.statusCode = HttpStatus.badGateway;
        } else if (path == '/pypi-ok/uv/') {
          seenPypiUa = req.headers.value(HttpHeaders.userAgentHeader);
          req.response.write(
            '<a href="../../packages/uv-0.13.13-py3-none-manylinux_2_17_aarch64.whl#sha256=$uvSha">uv</a>',
          );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      final resolver = RuntimeReleaseResolver(
        dio,
        nodeBaseUrls: ['$base/node-bad', '$base/node-ok'],
        pypiSimpleUrls: ['$base/pypi-bad', '$base/pypi-ok'],
        enableFallbackManifest: false,
      );

      final node = await resolver.resolveLatestNodeLts(
        RuntimeMirrorRegion.china,
        cancellation: RunCancellation(),
        allowFallback: false,
      );
      expect(node.version, 'v26.14.0');
      expect(node.sha256, nodeSha);
      expect(
        node.url,
        '$base/node-ok/v26.14.0/node-v26.14.0-linux-arm64.tar.gz',
      );

      final uv = await resolver.resolveLatestUv(
        RuntimeMirrorRegion.china,
        cancellation: RunCancellation(),
        allowFallback: false,
      );
      expect(uv.version, '0.13.13');
      expect(uv.sha256, uvSha);
      expect(seenPypiUa, RuntimeReleaseResolver.pypiUserAgent);
      expect(
        uv.url,
        '$base/packages/uv-0.13.13-py3-none-manylinux_2_17_aarch64.whl',
      );
    });

    test('falls back to pinned manifest when allowed and fails cleanly when disallowed', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final dio = Dio();
      addTearDown(() async {
        dio.close(force: true);
        await server.close(force: true);
      });
      server.listen((req) async {
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final resolver = RuntimeReleaseResolver(
        dio,
        nodeBaseUrls: ['$base/node'],
        pypiSimpleUrls: ['$base/pypi'],
      );

      final fallbackNode = await resolver.resolveLatestNodeLts(
        RuntimeMirrorRegion.china,
        cancellation: RunCancellation(),
        allowFallback: true,
      );
      expect(fallbackNode.version, 'v26.14.0');
      expect(fallbackNode.url, contains(RuntimeMirrorConfig.chinaNodeMirror));

      await expectLater(
        resolver.resolveLatestNodeLts(
          RuntimeMirrorRegion.china,
          cancellation: RunCancellation(),
          allowFallback: false,
        ),
        throwsA(
          isA<WorkspaceFailure>().having(
            (e) => e.code,
            'code',
            'releaseResolve',
          ),
        ),
      );
      await expectLater(
        resolver.resolveLatestUv(
          RuntimeMirrorRegion.china,
          cancellation: RunCancellation(),
          allowFallback: false,
        ),
        throwsA(
          isA<WorkspaceFailure>().having(
            (e) => e.code,
            'code',
            'releaseResolve',
          ),
        ),
      );
    });

    test('cancelling an idle metadata request throws ToolCancelled', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final dio = Dio();
      final arrived = Completer<void>();
      addTearDown(() async {
        dio.close(force: true);
        await server.close(force: true);
      });
      server.listen((req) async {
        req.response.write('[');
        await req.response.flush();
        if (!arrived.isCompleted) arrived.complete();
      });

      final cancellation = RunCancellation();
      final resolver = RuntimeReleaseResolver(
        dio,
        nodeBaseUrls: ['http://127.0.0.1:${server.port}/node'],
      );
      final pending = resolver.resolveLatestNodeLts(
        RuntimeMirrorRegion.global,
        cancellation: cancellation,
      );
      await arrived.future.timeout(const Duration(seconds: 5));
      cancellation.cancel();
      await expectLater(pending, throwsA(isA<ToolCancelled>()));
    });
  });
}
