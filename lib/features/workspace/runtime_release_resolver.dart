import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/error/failure.dart';
import '../tools/tool.dart';
import 'runtime_mirror_config.dart';

/// 解析托管预编译运行时（Node.js 最新 Active LTS 与 uv 最新稳定版）的发布清单与语义版本比较。
///
/// 输入：地区镜像配置与 Dio 客户端。
/// 输出：包含版本号、下载地址、回退地址与 64 位 SHA-256 摘要的 [ManagedBinaryRelease]。
/// 副作用：仅发起只读 HTTP GET 请求查询上游或镜像元数据。
class ManagedBinaryRelease {
  const ManagedBinaryRelease({
    required this.id,
    required this.version,
    required this.url,
    required this.sha256,
    this.fallbackUrls = const [],
    this.ltsCodename,
  });

  final String id;
  final String version;
  final String url;
  final String sha256;
  final List<String> fallbackUrls;
  final String? ltsCodename;

  List<String> get downloadUrls => [url, ...fallbackUrls];
}

class SemVer implements Comparable<SemVer> {
  const SemVer(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  /// 从任意版本输出（如 `v26.14.0`、`uv 0.13.13`、`Python 3.12.3`）提取首组语义版本号。
  static SemVer? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final match = RegExp(r'v?(\d+)\.(\d+)\.(\d+)').firstMatch(raw);
    if (match == null) return null;
    return SemVer(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
  }

  @override
  int compareTo(SemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  bool operator >(SemVer other) => compareTo(other) > 0;
  bool operator <(SemVer other) => compareTo(other) < 0;
  bool operator >=(SemVer other) => compareTo(other) >= 0;

  @override
  bool operator ==(Object other) =>
      other is SemVer &&
      major == other.major &&
      minor == other.minor &&
      patch == other.patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

abstract final class RuntimeVersionPolicy {
  /// Ubuntu 24.04 默认 APT 的 Node.js 为 v18.x（已 EOL）；低于此主版本直接标示可升级。
  static const minimumRecommendedNodeMajor = 22;

  static bool isUpdateAvailable(String? installedRaw, String? latestRaw) {
    final latest = SemVer.tryParse(latestRaw);
    if (latest == null) return false;
    final installed = SemVer.tryParse(installedRaw);
    if (installed == null) return true;
    return latest > installed;
  }

  static bool isLegacyNodeVersion(String? installedRaw) {
    final installed = SemVer.tryParse(installedRaw);
    if (installed == null) return false;
    return installed.major < minimumRecommendedNodeMajor;
  }
}

class RuntimeReleaseResolver {
  RuntimeReleaseResolver(
    this.dio, {
    this.nodeBaseUrls,
    this.pypiSimpleUrls,
    this.enableFallbackManifest = true,
  });

  final Dio dio;
  final List<String>? nodeBaseUrls;
  final List<String>? pypiSimpleUrls;
  final bool enableFallbackManifest;

  /// 清华等国内 PyPI 镜像会拦截非常规 UA；使用标准包管理器 UA 保持兼容。
  static const pypiUserAgent = 'pip/24.0';

  /// 2026-12 实测校验过的离线兜底发布清单，仅在所有在线元数据请求均失败时使用。
  static ManagedBinaryRelease fallbackNodeRelease(RuntimeMirrorRegion region) {
    const version = 'v26.14.0';
    const fileName = 'node-$version-linux-arm64.tar.gz';
    const digest =
        '206121672327663b8b41d73a3a72bd412f4e5d336aad55cbdb3abe4af06787c7';
    final mirrors = RuntimeMirrorConfig.nodeMirrorsFor(region);
    return ManagedBinaryRelease(
      id: 'node',
      version: version,
      url: '${mirrors.first}/$version/$fileName',
      fallbackUrls: [
        for (final mirror in mirrors.skip(1)) '$mirror/$version/$fileName',
      ],
      sha256: digest,
      ltsCodename: 'Lithium',
    );
  }

  static ManagedBinaryRelease fallbackUvRelease(RuntimeMirrorRegion region) {
    const version = '0.13.13';
    const relativePath =
        'packages/17/0a/db9a78edac5ae72c12efb58c087d11897cbd18c36d1bf06093b92019cbf4/'
        'uv-$version-py3-none-manylinux2014_aarch64.manylinux_2_17_aarch64.musllinux_1_1_aarch64.whl';
    const digest =
        '7b692e532e5246ff64ebe32dbe02fa5e06f80ef4a24dae7a96b8da6abecf837d';
    const officialUrl = 'https://files.pythonhosted.org/$relativePath';
    if (region == RuntimeMirrorRegion.china) {
      return const ManagedBinaryRelease(
        id: 'uv',
        version: version,
        url: 'https://pypi.tuna.tsinghua.edu.cn/$relativePath',
        fallbackUrls: [
          'https://mirrors.aliyun.com/pypi/$relativePath',
          officialUrl,
        ],
        sha256: digest,
      );
    }
    return const ManagedBinaryRelease(
      id: 'uv',
      version: version,
      url: officialUrl,
      sha256: digest,
    );
  }

  Future<ManagedBinaryRelease> resolveLatestNodeLts(
    RuntimeMirrorRegion region, {
    required RunCancellation cancellation,
    bool allowFallback = true,
  }) async {
    final bases = nodeBaseUrls ?? RuntimeMirrorConfig.nodeMirrorsFor(region);
    final token = _cancelTokenFor(cancellation);
    Object? lastError;

    for (var i = 0; i < bases.length; i++) {
      cancellation.throwIfCancelled();
      final base = _trimTrailingSlash(bases[i]);
      try {
        final indexResp = await dio.get<String>(
          '$base/index.json',
          cancelToken: token,
          options: Options(
            responseType: ResponseType.plain,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 20),
          ),
        );
        if (indexResp.statusCode != 200 || indexResp.data == null) {
          throw const WorkspaceFailure('releaseResolve', 'Node.js 版本索引不可用');
        }
        final entry = parseLatestNodeLts(indexResp.data!);
        if (entry == null) {
          throw const WorkspaceFailure(
            'releaseResolve',
            '未找到 ARM64 Node.js LTS',
          );
        }
        final fileName = 'node-${entry.version}-linux-arm64.tar.gz';
        final shaResp = await dio.get<String>(
          '$base/${entry.version}/SHASUMS256.txt',
          cancelToken: token,
          options: Options(
            responseType: ResponseType.plain,
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 20),
          ),
        );
        if (shaResp.statusCode != 200 || shaResp.data == null) {
          throw const WorkspaceFailure('releaseResolve', 'Node.js 校验摘要不可用');
        }
        final digest = parseNodeSha256(shaResp.data!, fileName);
        if (digest == null) {
          throw const WorkspaceFailure(
            'releaseResolve',
            'SHASUMS256 中缺少 ARM64 归档摘要',
          );
        }
        final fallbacks = [
          for (var j = i + 1; j < bases.length; j++)
            '${_trimTrailingSlash(bases[j])}/${entry.version}/$fileName',
        ];
        return ManagedBinaryRelease(
          id: 'node',
          version: entry.version,
          url: '$base/${entry.version}/$fileName',
          fallbackUrls: fallbacks,
          sha256: digest,
          ltsCodename: entry.ltsCodename,
        );
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || cancellation.isCancelled) {
          throw const ToolCancelled();
        }
        lastError = error;
      } catch (error) {
        if (cancellation.isCancelled || error is ToolCancelled) {
          throw const ToolCancelled();
        }
        lastError = error;
      }
    }

    if (allowFallback && enableFallbackManifest) {
      return fallbackNodeRelease(region);
    }
    if (lastError is Failure) throw lastError;
    throw const WorkspaceFailure('releaseResolve', '无法获取 Node.js 最新 LTS 版本信息');
  }

  Future<ManagedBinaryRelease> resolveLatestUv(
    RuntimeMirrorRegion region, {
    required RunCancellation cancellation,
    bool allowFallback = true,
  }) async {
    final bases =
        pypiSimpleUrls ?? RuntimeMirrorConfig.pypiSimpleMirrorsFor(region);
    final token = _cancelTokenFor(cancellation);
    Object? lastError;

    for (final rawBase in bases) {
      cancellation.throwIfCancelled();
      final base = _trimTrailingSlash(rawBase);
      final pageUrl = '$base/uv/';
      try {
        final resp = await dio.get<String>(
          pageUrl,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.plain,
            headers: const {'User-Agent': pypiUserAgent, 'Accept': 'text/html'},
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 25),
          ),
        );
        if (resp.statusCode != 200 || resp.data == null) {
          throw const WorkspaceFailure('releaseResolve', 'uv 软件源索引不可用');
        }
        final parsed = parseLatestUvWheel(resp.data!, Uri.parse(pageUrl));
        if (parsed == null) {
          throw const WorkspaceFailure('releaseResolve', '未找到 ARM64 uv 安装包');
        }
        return parsed;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || cancellation.isCancelled) {
          throw const ToolCancelled();
        }
        lastError = error;
      } catch (error) {
        if (cancellation.isCancelled || error is ToolCancelled) {
          throw const ToolCancelled();
        }
        lastError = error;
      }
    }

    if (allowFallback && enableFallbackManifest) {
      return fallbackUvRelease(region);
    }
    if (lastError is Failure) throw lastError;
    throw const WorkspaceFailure('releaseResolve', '无法获取 uv 最新版本信息');
  }

  /// 从 Node.js `index.json` 中挑选最高语义版本的 ARM64 Active LTS 条目。
  static ({String version, String ltsCodename})? parseLatestNodeLts(
    String indexJson,
  ) {
    final decoded = jsonDecode(indexJson);
    if (decoded is! List) return null;

    SemVer? bestSemVer;
    ({String version, String ltsCodename})? best;

    for (final item in decoded) {
      if (item is! Map) continue;
      final lts = item['lts'];
      if (lts is! String || lts.trim().isEmpty) continue;
      final version = item['version'];
      if (version is! String || !version.startsWith('v')) continue;
      final files = item['files'];
      if (files is! List || !files.contains('linux-arm64')) continue;
      final parsed = SemVer.tryParse(version);
      if (parsed == null) continue;
      if (bestSemVer == null || parsed > bestSemVer) {
        bestSemVer = parsed;
        best = (version: version, ltsCodename: lts.trim());
      }
    }
    return best;
  }

  /// 解析 `SHASUMS256.txt` 中指定文件名的 64 位小写 SHA-256 哈希。
  static String? parseNodeSha256(String content, String fileName) {
    final pattern = RegExp(
      r'^([0-9a-fA-F]{64})\s+\*?([^\s]+)\s*$',
      multiLine: true,
    );
    for (final match in pattern.allMatches(content)) {
      if (match.group(2) == fileName) {
        return match.group(1)!.toLowerCase();
      }
    }
    return null;
  }

  /// 解析 PEP 503 Simple HTML 页面，挑选语义版本最高的稳定版 ARM64 Linux wheel。
  ///
  /// 镜像站 HTML 链接按字典序排列（例如 `0.9.9` 会排在 `0.13.13` 之后），
  /// 必须以 SemVer 比较；同版本下优先 `manylinux_2_17` / `manylinux2014` 以兼顾更广 glibc。
  static ManagedBinaryRelease? parseLatestUvWheel(String html, Uri pageUri) {
    final linkPattern = RegExp(
      r'''href=["']([^"']*uv-(\d+\.\d+\.\d+)-py3-none-([^"']*aarch64)\.whl)#sha256=([0-9a-fA-F]{64})["']''',
    );

    SemVer? bestSemVer;
    int bestPriority = -1;
    ManagedBinaryRelease? best;

    for (final match in linkPattern.allMatches(html)) {
      final rawHref = match.group(1)!;
      final versionStr = match.group(2)!;
      final platformTag = match.group(3)!;
      final sha = match.group(4)!.toLowerCase();

      if (!platformTag.contains('manylinux')) continue;
      final semVer = SemVer.tryParse(versionStr);
      if (semVer == null) continue;

      final priority =
          (platformTag.contains('manylinux_2_17') ||
              platformTag.contains('manylinux2014'))
          ? 2
          : 1;

      final isBetter =
          bestSemVer == null ||
          semVer > bestSemVer ||
          (semVer == bestSemVer && priority > bestPriority);
      if (!isBetter) continue;

      final resolvedUrl = pageUri.resolve(rawHref).toString();
      bestSemVer = semVer;
      bestPriority = priority;
      best = ManagedBinaryRelease(
        id: 'uv',
        version: versionStr,
        url: resolvedUrl,
        sha256: sha,
      );
    }

    return best;
  }

  static CancelToken _cancelTokenFor(RunCancellation cancellation) {
    final token = CancelToken();
    cancellation.whenCancelled.then((_) {
      if (!token.isCancelled) token.cancel();
    });
    return token;
  }

  static String _trimTrailingSlash(String url) =>
      url.endsWith('/') ? url.substring(0, url.length - 1) : url;
}
