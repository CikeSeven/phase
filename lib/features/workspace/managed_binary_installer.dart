import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../tools/tool.dart';
import 'process_api.g.dart';
import 'process_driver.dart';
import 'runtime_release_resolver.dart';

/// 托管预编译二进制运行时（Node.js LTS 与 uv/uvx）的下载、校验与原子切换安装器。
///
/// 输入：已解析并含 SHA-256 摘要的 [ManagedBinaryRelease]、rootfs 路径与本次独占 scratch 目录。
/// 输出：无返回值；失败抛出 [WorkspaceFailure]，取消抛出 [ToolCancelled]。
/// 副作用：在 `<prefix>/lib/<tool>/` 下落地新版本并原子切换 `<prefix>/bin/` 软链；
/// 任何阶段失败或取消均清理暂存并完整保留旧版本。
class ManagedBinaryInstaller {
  ManagedBinaryInstaller(
    this.driver,
    this.dio, {
    this.guestPrefix = '/usr/local',
    this.hostRootPrefix,
  });

  final ProcessDriver driver;
  final Dio dio;

  /// guest 内安装前缀；生产固定为 `/usr/local`，宿主机测试可定向至临时目录。
  final String guestPrefix;

  /// 宿主机视角对应 `guestPrefix` 的真实目录；默认拼在 `<rootfs>/usr/local`。
  final String? hostRootPrefix;

  static const maxNodeArchiveBytes = 160 * 1024 * 1024;
  static const maxUvWheelBytes = 64 * 1024 * 1024;
  static const maxUvBinaryBytes = 96 * 1024 * 1024;
  static const _outputLimitBytes = 2 * 1024 * 1024;

  static final _nodeVersionPattern = RegExp(r'^v\d+\.\d+\.\d+$');
  static final _uvVersionPattern = RegExp(r'^\d+\.\d+\.\d+$');

  String _hostPrefix(String rootfs) =>
      hostRootPrefix ??
      p.join(rootfs, guestPrefix.replaceFirst(RegExp(r'^/'), ''));

  /// 下载、校验并原子部署 Node.js LTS 到 `<prefix>/lib/nodejs/<version>`。
  Future<void> installNode({
    required ManagedBinaryRelease release,
    required String owner,
    required String rootfs,
    required String guestCwd,
    required Directory hostScratch,
    required RunCancellation cancellation,
    required void Function(String line) onOutput,
  }) async {
    if (!_nodeVersionPattern.hasMatch(release.version)) {
      throw const WorkspaceFailure('invalidVersion', 'Node.js 版本号格式无效');
    }
    final archiveName = 'node-${release.version}.tar.gz';
    final hostArchive = File(p.join(hostScratch.path, archiveName));
    final guestArchive = p.posix.join(guestCwd, archiveName);

    try {
      await _downloadAndVerify(
        release: release,
        label: 'Node.js ${release.version}',
        target: hostArchive,
        maxBytes: maxNodeArchiveBytes,
        cancellation: cancellation,
        onOutput: onOutput,
      );
      cancellation.throwIfCancelled();
      onOutput('正在解压并切换 Node.js ${release.version}');
      final stagingId = generateId();
      final script = _nodeSwitchScript(
        prefix: guestPrefix,
        version: release.version,
        guestArchive: guestArchive,
        stagingId: stagingId,
      );
      await _runGuestScript(
        owner: owner,
        rootfs: rootfs,
        cwd: guestCwd,
        script: script,
        cancellation: cancellation,
        onOutput: onOutput,
        failureCode: 'nodeInstall',
        failureMessage: 'Node.js ${release.version} 解压或切换失败，已保留原版本',
      );
    } finally {
      if (await hostArchive.exists()) {
        try {
          await hostArchive.delete();
        } on FileSystemException {
          // 忽略临时文件清理失败，外层 scratch 会统一清理。
        }
      }
    }
  }

  /// 下载、校验 PyPI wheel，提取 `uv` 与 `uvx` 二进制并原子切换到 `<prefix>/bin/`。
  Future<void> installUv({
    required ManagedBinaryRelease release,
    required String owner,
    required String rootfs,
    required String guestCwd,
    required Directory hostScratch,
    required RunCancellation cancellation,
    required void Function(String line) onOutput,
  }) async {
    if (!_uvVersionPattern.hasMatch(release.version)) {
      throw const WorkspaceFailure('invalidVersion', 'uv 版本号格式无效');
    }
    final wheelName = 'uv-${release.version}.whl';
    final hostWheel = File(p.join(hostScratch.path, wheelName));
    final stagingId = generateId();
    final hostBase = Directory(p.join(_hostPrefix(rootfs), 'lib', 'uv'));
    final hostStaging = Directory(p.join(hostBase.path, '.staging-$stagingId'));
    final guestStaging = p.posix.join(
      guestPrefix,
      'lib',
      'uv',
      '.staging-$stagingId',
    );

    try {
      await _downloadAndVerify(
        release: release,
        label: 'uv ${release.version}',
        target: hostWheel,
        maxBytes: maxUvWheelBytes,
        headers: const {'User-Agent': RuntimeReleaseResolver.pypiUserAgent},
        cancellation: cancellation,
        onOutput: onOutput,
      );
      cancellation.throwIfCancelled();
      onOutput('正在提取 uv / uvx ${release.version}');
      await hostStaging.create(recursive: true);
      // 宿主侧 setModes 仅放行 staging/ 路径；权限设置统一交由下方 guest 脚本完成。
      await _extractUvBinaries(hostWheel, hostStaging, cancellation);
      cancellation.throwIfCancelled();
      onOutput('正在验证并切换 uv ${release.version}');
      final script = _uvSwitchScript(
        prefix: guestPrefix,
        version: release.version,
        guestStaging: guestStaging,
        stagingId: stagingId,
      );
      await _runGuestScript(
        owner: owner,
        rootfs: rootfs,
        cwd: guestCwd,
        script: script,
        cancellation: cancellation,
        onOutput: onOutput,
        failureCode: 'uvInstall',
        failureMessage: 'uv ${release.version} 验证或切换失败，已保留原版本',
      );
    } finally {
      if (await hostWheel.exists()) {
        try {
          await hostWheel.delete();
        } on FileSystemException {
          // 外层 scratch 兜底清理。
        }
      }
      if (await hostStaging.exists()) {
        try {
          await hostStaging.delete(recursive: true);
        } on FileSystemException {
          // 切换成功后 staging 已被移走；失败时尽量回收残余目录。
        }
      }
    }
  }

  Future<void> _downloadAndVerify({
    required ManagedBinaryRelease release,
    required String label,
    required File target,
    required int maxBytes,
    required RunCancellation cancellation,
    required void Function(String line) onOutput,
    Map<String, String> headers = const {},
  }) async {
    final token = CancelToken();
    cancellation.whenCancelled.then((_) {
      if (!token.isCancelled) token.cancel();
    });

    Object? lastError;
    final urls = release.downloadUrls;
    for (var i = 0; i < urls.length; i++) {
      cancellation.throwIfCancelled();
      final url = urls[i];
      if (await target.exists()) await target.delete();
      onOutput(i == 0 ? '正在下载 $label' : '主镜像不可用，正在从备用源下载 $label');
      try {
        final response = await dio.get<ResponseBody>(
          url,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.stream,
            headers: headers.isEmpty ? null : headers,
            connectTimeout: const Duration(seconds: 20),
            receiveTimeout: const Duration(seconds: 60),
          ),
        );
        if (response.statusCode != 200 || response.data == null) {
          throw WorkspaceFailure('downloadFailed', '$label 下载失败');
        }
        final contentLength = int.tryParse(
          response.headers.value(Headers.contentLengthHeader) ?? '',
        );
        if (contentLength != null && contentLength > maxBytes) {
          throw WorkspaceFailure('downloadSize', '$label 文件大小超出上限');
        }
        final output = await target.open(mode: FileMode.write);
        var received = 0;
        var lastReportedBytes = 0;
        var lastReportedAt = DateTime.fromMillisecondsSinceEpoch(0);
        try {
          await for (final chunk in response.data!.stream) {
            cancellation.throwIfCancelled();
            received += chunk.length;
            if (received > maxBytes) {
              throw WorkspaceFailure('downloadSize', '$label 文件大小超出上限');
            }
            await output.writeFrom(chunk);
            final now = DateTime.now();
            final shouldReport =
                received - lastReportedBytes >= 2 * 1024 * 1024 ||
                now.difference(lastReportedAt).inMilliseconds >= 600 ||
                (contentLength != null && received == contentLength);
            if (shouldReport) {
              lastReportedBytes = received;
              lastReportedAt = now;
              onOutput(_formatDownloadProgress(label, received, contentLength));
            }
          }
        } finally {
          await output.close();
        }
        if (received == 0 ||
            (contentLength != null && received != contentLength)) {
          throw WorkspaceFailure('downloadSize', '$label 下载不完整');
        }
        onOutput('正在校验 $label SHA-256');
        final digest = await sha256.bind(target.openRead()).first;
        if (digest.toString().toLowerCase() != release.sha256.toLowerCase()) {
          throw WorkspaceFailure('digestMismatch', '$label 校验失败，已中止安装');
        }
        return;
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || cancellation.isCancelled) {
          throw const ToolCancelled();
        }
        lastError = error;
      } on WorkspaceFailure catch (error) {
        if (error.code == 'digestMismatch') rethrow;
        lastError = error;
      } catch (error) {
        if (cancellation.isCancelled || error is ToolCancelled) {
          throw const ToolCancelled();
        }
        lastError = error;
      }
    }

    if (lastError is Failure) throw lastError;
    throw WorkspaceFailure('downloadFailed', '$label 下载失败，请检查网络后重试');
  }

  /// 从 PyPI wheel ZIP 中仅提取 `*.data/scripts/uv` 与 `*.data/scripts/uvx`。
  Future<void> _extractUvBinaries(
    File wheel,
    Directory staging,
    RunCancellation cancellation,
  ) async {
    final input = InputFileStream(wheel.path);
    final extracted = <String>{};
    try {
      final archive = ZipDecoder().decodeStream(input);
      for (final file in archive) {
        cancellation.throwIfCancelled();
        if (!file.isFile) continue;
        final normalized = file.name.replaceAll('\\', '/');
        if (normalized.contains('..') || normalized.startsWith('/')) {
          throw const WorkspaceFailure('archivePath', 'uv 安装包包含无效路径');
        }
        final String? targetName;
        if (normalized.endsWith('.data/scripts/uv')) {
          targetName = 'uv';
        } else if (normalized.endsWith('.data/scripts/uvx')) {
          targetName = 'uvx';
        } else {
          targetName = null;
        }
        if (targetName == null) continue;
        if (file.size <= 0 || file.size > maxUvBinaryBytes) {
          throw const WorkspaceFailure('archiveLimit', 'uv 可执行文件大小异常');
        }
        final destination = File(p.join(staging.path, targetName));
        final out = OutputFileStream(destination.path);
        try {
          file.writeContent(out);
        } finally {
          await out.close();
        }
        extracted.add(targetName);
        if (extracted.length == 2) break;
      }
    } on WorkspaceFailure {
      rethrow;
    } on ToolCancelled {
      rethrow;
    } catch (_) {
      throw const WorkspaceFailure('archiveInvalid', 'uv 安装包解析失败');
    } finally {
      await input.close();
    }

    if (!extracted.contains('uv') || !extracted.contains('uvx')) {
      throw const WorkspaceFailure('archiveInvalid', 'uv 安装包缺少可执行文件');
    }
  }

  Future<void> _runGuestScript({
    required String owner,
    required String rootfs,
    required String cwd,
    required String script,
    required RunCancellation cancellation,
    required void Function(String line) onOutput,
    required String failureCode,
    required String failureMessage,
  }) async {
    cancellation.throwIfCancelled();
    final recentOutput = <String>[];
    final process = await driver.start(
      LinuxProcessSpec(
        ownerId: owner,
        processId: generateId(),
        rootfs: rootfs,
        executable: '/bin/sh',
        argv: ['-c', script],
        cwd: cwd,
        environment: {'DEBIAN_FRONTEND': 'noninteractive'},
        outputLimitBytes: _outputLimitBytes,
      ),
      (_, bytes) async {
        final text = utf8.decode(bytes, allowMalformed: true);
        for (final rawLine in text.split(RegExp(r'[\r\n]+'))) {
          final trimmed = rawLine.trim();
          if (trimmed.isNotEmpty) {
            onOutput(trimmed);
            recentOutput.add(
              trimmed.length > 200 ? trimmed.substring(0, 200) : trimmed,
            );
            if (recentOutput.length > 3) recentOutput.removeAt(0);
          }
        }
      },
    );
    try {
      await process.closeInput();
    } catch (_) {
      if (cancellation.isCancelled) {
        await process.cancel();
      } else {
        rethrow;
      }
    }
    final event = await waitForProcess(process, cancellation);
    cancellation.throwIfCancelled();
    if (event.cancelled) throw const ToolCancelled();
    final failed =
        event.exitCode != 0 ||
        event.signal != null ||
        event.error != null ||
        event.timedOut ||
        event.outputLimitExceeded;
    if (failed) {
      final tail = recentOutput.isEmpty
          ? ''
          : ' tail=${recentOutput.join(' | ')}';
      AppLogger.error(
        '托管运行时切换失败 code=$failureCode exit=${event.exitCode} '
        'signal=${event.signal} timedOut=${event.timedOut}$tail',
      );
      throw WorkspaceFailure(failureCode, failureMessage);
    }
  }

  /// 生成 Node.js 解压与原子切换脚本。
  ///
  /// 使用 `tar --no-same-owner` 避免 PRoot 环境下 `chown` 报权限错误；
  /// 并把 `<node>/etc/npmrc` 软链至 `/etc/npmrc`，让系统级镜像配置在升级后继续生效且不覆盖 `/root/.npmrc`。
  static String _nodeSwitchScript({
    required String prefix,
    required String version,
    required String guestArchive,
    required String stagingId,
  }) {
    final qPrefix = _shQuote(prefix);
    final qVersion = _shQuote(version);
    final qArchive = _shQuote(guestArchive);
    final qStagingId = _shQuote(stagingId);
    return '''
set -eu
PREFIX=$qPrefix
VERSION=$qVersion
ARCHIVE=$qArchive
SID=$qStagingId
BASE="\$PREFIX/lib/nodejs"
BIN="\$PREFIX/bin"
STAGING="\$BASE/.staging-\$SID"
TARGET="\$BASE/\$VERSION"
BACKUP="\$BASE/.backup-\$SID"
cleanup() {
  rm -rf "\$STAGING"
  rm -f "\$BASE/.current-\$SID" "\$BIN/.link-\$SID-"*
}
trap cleanup EXIT
mkdir -p "\$BASE" "\$BIN" "\$STAGING"
chmod 755 "\$BASE" "\$STAGING"
tar --no-same-owner -xzf "\$ARCHIVE" -C "\$STAGING" --strip-components=1
if [ ! -x "\$STAGING/bin/node" ]; then
  printf 'Node binary missing after extract\\n' >&2
  exit 1
fi
"\$STAGING/bin/node" --version >/dev/null
mkdir -p "\$STAGING/etc"
chmod 755 "\$STAGING/etc"
ln -sfn /etc/npmrc "\$STAGING/etc/npmrc"
if [ -e "\$TARGET" ]; then
  mv -T "\$TARGET" "\$BACKUP"
  if ! mv -T "\$STAGING" "\$TARGET"; then
    mv -T "\$BACKUP" "\$TARGET" || true
    exit 1
  fi
  rm -rf "\$BACKUP"
else
  mv -T "\$STAGING" "\$TARGET"
fi
ln -s "\$VERSION" "\$BASE/.current-\$SID"
mv -fT "\$BASE/.current-\$SID" "\$BASE/current"
for cmd in node npm npx; do
  if [ ! -e "\$TARGET/bin/\$cmd" ]; then
    printf 'Missing Node command: %s\\n' "\$cmd" >&2
    exit 1
  fi
  ln -s "../lib/nodejs/current/bin/\$cmd" "\$BIN/.link-\$SID-\$cmd"
  mv -fT "\$BIN/.link-\$SID-\$cmd" "\$BIN/\$cmd"
done
if [ -e "\$TARGET/bin/corepack" ]; then
  ln -s "../lib/nodejs/current/bin/corepack" "\$BIN/.link-\$SID-corepack"
  mv -fT "\$BIN/.link-\$SID-corepack" "\$BIN/corepack"
elif [ -L "\$BIN/corepack" ]; then
  rm -f "\$BIN/corepack"
fi
for entry in "\$BASE"/v*; do
  if [ -d "\$entry" ] && [ "\$entry" != "\$TARGET" ]; then
    rm -rf "\$entry"
  fi
done
''';
  }

  /// 生成 uv/uvx 验证与原子切换脚本。
  static String _uvSwitchScript({
    required String prefix,
    required String version,
    required String guestStaging,
    required String stagingId,
  }) {
    final qPrefix = _shQuote(prefix);
    final qVersion = _shQuote(version);
    final qStaging = _shQuote(guestStaging);
    final qStagingId = _shQuote(stagingId);
    return '''
set -eu
PREFIX=$qPrefix
VERSION=$qVersion
STAGING=$qStaging
SID=$qStagingId
BASE="\$PREFIX/lib/uv"
BIN="\$PREFIX/bin"
TARGET="\$BASE/\$VERSION"
BACKUP="\$BASE/.backup-\$SID"
cleanup() {
  rm -rf "\$STAGING"
  rm -f "\$BASE/.current-\$SID" "\$BIN/.link-\$SID-"*
}
trap cleanup EXIT
mkdir -p "\$BASE" "\$BIN"
chmod 755 "\$BASE" "\$STAGING" "\$STAGING/uv" "\$STAGING/uvx"
"\$STAGING/uv" --version >/dev/null
"\$STAGING/uvx" --version >/dev/null
if [ -e "\$TARGET" ]; then
  mv -T "\$TARGET" "\$BACKUP"
  if ! mv -T "\$STAGING" "\$TARGET"; then
    mv -T "\$BACKUP" "\$TARGET" || true
    exit 1
  fi
  rm -rf "\$BACKUP"
else
  mv -T "\$STAGING" "\$TARGET"
fi
ln -s "\$VERSION" "\$BASE/.current-\$SID"
mv -fT "\$BASE/.current-\$SID" "\$BASE/current"
for cmd in uv uvx; do
  ln -s "../lib/uv/current/\$cmd" "\$BIN/.link-\$SID-\$cmd"
  mv -fT "\$BIN/.link-\$SID-\$cmd" "\$BIN/\$cmd"
done
for entry in "\$BASE"/*; do
  base_name=\$(basename "\$entry")
  case "\$base_name" in
    "\$VERSION"|current|.*) ;;
    *) rm -rf "\$entry" ;;
  esac
done
''';
  }

  static String _formatDownloadProgress(
    String label,
    int received,
    int? total,
  ) {
    final gotMb = (received / 1048576).toStringAsFixed(1);
    if (total != null && total > 0) {
      final percent = ((received / total) * 100).clamp(0, 100).floor();
      final totalMb = (total / 1048576).toStringAsFixed(1);
      return '正在下载 $label · $percent% ($gotMb / $totalMb MiB)';
    }
    return '正在下载 $label · $gotMb MiB';
  }

  static String _shQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";
}
