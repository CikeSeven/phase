import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

/// 管理 Ubuntu 环境地区镜像探测与系统级包管理器源配置。
///
/// 输入：rootfs 路径、地区探测端点或已知地区。
/// 输出：对应地区的镜像地址集合与 `/etc/` 下的托管配置文件。
/// 副作用：仅在明确允许写入时创建或更新带 `# Managed by Phase` 标记的系统级配置文件，
/// 不覆盖用户自定义的 `/etc/` 文件或 `/root/` 下的个人配置。
enum RuntimeMirrorRegion { china, global }

abstract final class RuntimeMirrorConfig {
  static const managedHeader = '# Managed by Phase';
  static const traceUrl = 'https://www.cloudflare.com/cdn-cgi/trace';

  static const upstreamAptMirror = 'http://ports.ubuntu.com/ubuntu-ports';
  static const chinaAptMirror =
      'http://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports';

  static const upstreamNodeMirror = 'https://nodejs.org/dist';
  static const chinaNodeMirror = 'https://npmmirror.com/mirrors/node';

  static const upstreamPypiSimpleMirror = 'https://pypi.org/simple';
  static const chinaPypiSimpleMirror =
      'https://pypi.tuna.tsinghua.edu.cn/simple';
  static const aliyunPypiSimpleMirror =
      'https://mirrors.aliyun.com/pypi/simple';

  static const chinaNpmRegistry = 'https://registry.npmmirror.com';
  static const chinaUvPythonMirror =
      'https://registry.npmmirror.com/-/binary/python-build-standalone';

  static String aptMirrorFor(RuntimeMirrorRegion region) => switch (region) {
    RuntimeMirrorRegion.china => chinaAptMirror,
    RuntimeMirrorRegion.global => upstreamAptMirror,
  };

  static List<String> nodeMirrorsFor(RuntimeMirrorRegion region) =>
      switch (region) {
        RuntimeMirrorRegion.china => const [
          chinaNodeMirror,
          upstreamNodeMirror,
        ],
        RuntimeMirrorRegion.global => const [upstreamNodeMirror],
      };

  static List<String> pypiSimpleMirrorsFor(RuntimeMirrorRegion region) =>
      switch (region) {
        RuntimeMirrorRegion.china => const [
          chinaPypiSimpleMirror,
          aliyunPypiSimpleMirror,
          upstreamPypiSimpleMirror,
        ],
        RuntimeMirrorRegion.global => const [upstreamPypiSimpleMirror],
      };

  /// 通过一次轻量探测判断地区；探测失败时回落为 global，取消异常原样上抛。
  static Future<RuntimeMirrorRegion> detectRegion(
    Dio dio, {
    String traceUrl = RuntimeMirrorConfig.traceUrl,
    CancelToken? cancelToken,
  }) async {
    try {
      final response = await dio.get<String>(
        traceUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );
      final location = RegExp(
        r'^loc=(\S+)',
        multiLine: true,
      ).firstMatch(response.data ?? '')?.group(1);
      if (location == 'CN') return RuntimeMirrorRegion.china;
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) rethrow;
    }
    return RuntimeMirrorRegion.global;
  }

  /// 优先从已安装的 Ubuntu APT 源配置读取地区，减少重复探测；无法判断时再发起探测。
  static Future<RuntimeMirrorRegion> resolveRegionForRootfs(
    Directory rootfs,
    Dio dio, {
    String traceUrl = RuntimeMirrorConfig.traceUrl,
    CancelToken? cancelToken,
  }) async {
    final sources = File(
      p.join(rootfs.path, 'etc', 'apt', 'sources.list.d', 'ubuntu.sources'),
    );
    if (await sources.exists()) {
      try {
        final content = await sources.readAsString();
        if (content.contains(chinaAptMirror) ||
            content.contains('mirrors.tuna.tsinghua.edu.cn')) {
          return RuntimeMirrorRegion.china;
        }
        if (content.contains(upstreamAptMirror)) {
          return RuntimeMirrorRegion.global;
        }
      } on FileSystemException {
        // 无法读取时降级为在线探测。
      }
    }
    return detectRegion(dio, traceUrl: traceUrl, cancelToken: cancelToken);
  }

  /// 写入系统级 pip、uv 与 npm 镜像配置。
  ///
  /// - `china`：写入国内镜像；若目标已存在且非 Phase 托管则保留用户原配置。
  /// - `global`：仅清理带托管标记的旧配置，使用各工具官方默认源。
  static Future<void> ensurePackageManagerMirrors(
    Directory rootfs,
    RuntimeMirrorRegion region,
  ) async {
    await _syncManagedFile(
      File(p.join(rootfs.path, 'etc', 'pip.conf')),
      region == RuntimeMirrorRegion.china
          ? '$managedHeader\n'
                '[global]\n'
                'index-url = $chinaPypiSimpleMirror\n'
          : null,
    );
    await _syncManagedFile(
      File(p.join(rootfs.path, 'etc', 'uv', 'uv.toml')),
      region == RuntimeMirrorRegion.china
          ? '$managedHeader\n'
                'python-install-mirror = "$chinaUvPythonMirror"\n'
                '\n'
                '[[index]]\n'
                'url = "$chinaPypiSimpleMirror"\n'
                'default = true\n'
          : null,
    );
    await _syncManagedFile(
      File(p.join(rootfs.path, 'etc', 'npmrc')),
      region == RuntimeMirrorRegion.china
          ? '$managedHeader\n'
                'registry=$chinaNpmRegistry\n'
          : null,
    );
  }

  static Future<void> _syncManagedFile(File file, String? content) async {
    final exists = await file.exists();
    if (exists) {
      final current = await file.readAsString();
      if (!current.startsWith(managedHeader)) return;
      if (content == null) {
        await file.delete();
        return;
      }
      if (current == content) return;
      await file.writeAsString(content);
      return;
    }
    if (content == null) return;
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }
}
