import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../tools/tool.dart';
import 'dependency_profiles.dart';
import 'managed_binary_installer.dart';
import 'process_api.g.dart';
import 'process_driver.dart';
import 'runtime_mirror_config.dart';
import 'runtime_release_resolver.dart';

/// 托管依赖安装与升级：按需执行 APT 安装及托管预编译运行时（Node.js LTS、uv）的
/// 校验下载与原子切换，同步补齐系统级镜像配置，最后逐组验证并记录版本。
/// 失败或取消保留已知状态；不替换 rootfs，因此可与模型运行并发。
class DependencyInstaller {
  DependencyInstaller(
    this.repository,
    this.driver, {
    this.taskOwner,
    this.dio,
    this.releaseResolver,
    this.binaryInstaller,
    this.mirrorRegion,
  });

  final WorkspaceRepository repository;
  final ProcessDriver driver;
  final String? taskOwner;
  final Dio? dio;
  final RuntimeReleaseResolver? releaseResolver;
  final ManagedBinaryInstaller? binaryInstaller;
  final RuntimeMirrorRegion? mirrorRegion;

  static const outputLimitBytes = 8 * 1024 * 1024;

  // apt otherwise suppresses transfer progress when stdout is a pipe. Keep
  // native CR-delimited progress without allocating a PTY or mixing streams.
  static const _apt =
      'apt-get -q=0 -o APT::Color=0 -o Dpkg::Use-Pty=0 '
      '-o DPkg::Lock::Timeout=60 -o Acquire::Retries=2 '
      '-o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30';

  /// 每个步骤在 guest 内执行的完整 shell 命令；测试覆写此方法注入假命令。
  /// 验证步按组单独执行，此时传入单元素列表。
  String commandFor(DependencyStep step, List<DependencyProfile> profiles) {
    final aptPackages = <String>{
      for (final profile in profiles) ...[
        if (!profile.isManagedBinary) ...profile.packages,
        ...profile.runtimeAptPackages,
      ],
    }.toList();
    return switch (step) {
      // 自愈步：失败只降级为警告，后续 apt 仍是权威判定。
      DependencyStep.repairing => 'dpkg --configure -a',
      DependencyStep.updating => '$_apt -o APT::Update::Error-Mode=any update',
      DependencyStep.installing =>
        '$_apt install -y --no-install-recommends '
            'ca-certificates ${aptPackages.join(' ')}',
      DependencyStep.verifying =>
        profiles
            .map(
              (profile) => profile.configureCommand == null
                  ? profile.verifyCommand
                  : '(\n${profile.configureCommand}\n) && '
                        '${profile.verifyCommand}',
            )
            .join(' && '),
    };
  }

  /// 解析所选托管二进制运行时的最新版本清单；测试可覆写以隔离网络。
  Future<Map<String, ManagedBinaryRelease>> resolveManagedReleases(
    List<DependencyProfile> profiles,
    RuntimeMirrorRegion region,
    RunCancellation cancellation,
    void Function(String line) onOutput, {
    required Dio dio,
  }) async {
    final resolver = releaseResolver ?? RuntimeReleaseResolver(dio);
    final releases = <String, ManagedBinaryRelease>{};
    for (final profile in profiles) {
      cancellation.throwIfCancelled();
      switch (profile.installSource) {
        case DependencyInstallSource.managedNodeLts:
          onOutput('正在解析 Node.js 最新 Active LTS 版本');
          final release = await resolver.resolveLatestNodeLts(
            region,
            cancellation: cancellation,
          );
          final codename = release.ltsCodename == null
              ? ''
              : '（LTS ${release.ltsCodename}）';
          onOutput('已选定 Node.js ${release.version}$codename');
          releases[profile.id] = release;
        case DependencyInstallSource.managedUv:
          onOutput('正在解析 uv 最新稳定版本');
          final release = await resolver.resolveLatestUv(
            region,
            cancellation: cancellation,
          );
          onOutput('已选定 uv ${release.version}');
          releases[profile.id] = release;
        case DependencyInstallSource.apt:
          break;
      }
    }
    return releases;
  }

  /// 下载、校验并原子切换单个托管二进制运行时；测试可覆写以隔离真实二进制执行。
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
    final installer = binaryInstaller ?? ManagedBinaryInstaller(driver, dio);
    switch (profile.installSource) {
      case DependencyInstallSource.managedNodeLts:
        await installer.installNode(
          release: release,
          owner: owner,
          rootfs: rootfs,
          guestCwd: guestCwd,
          hostScratch: hostScratch,
          cancellation: cancellation,
          onOutput: onOutput,
        );
      case DependencyInstallSource.managedUv:
        await installer.installUv(
          release: release,
          owner: owner,
          rootfs: rootfs,
          guestCwd: guestCwd,
          hostScratch: hostScratch,
          cancellation: cancellation,
          onOutput: onOutput,
        );
      case DependencyInstallSource.apt:
        break;
    }
  }

  /// 安装或升级所选依赖组；返回按组记录的安装结果。
  Future<Map<String, InstalledDependency>> install(
    RunCancellation cancellation,
    void Function(DependencyStep step, String line) onOutput, {
    List<DependencyProfile>? profiles,
    String taskLabel = '安装开发依赖',
  }) async {
    final selectedProfiles = profiles ?? DependencyProfile.base;
    if (selectedProfiles.isEmpty) {
      throw const WorkspaceFailure('emptyProfile', '没有选择要安装的依赖');
    }
    final managedProfiles = [
      for (final profile in selectedProfiles)
        if (profile.isManagedBinary) profile,
    ];

    repository.beginDependencyChange();
    final owner = taskOwner ?? 'deps-${generateId()}';
    final cwd = '/tmp/phase-deps-${generateId()}';
    Directory? scratch;
    final ownedDio = dio == null
        ? Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 20),
              receiveTimeout: const Duration(seconds: 60),
            ),
          )
        : null;
    final activeDio = dio ?? ownedDio!;
    final stops = driver.stops.listen((id) {
      if (id == owner) cancellation.cancel();
    });
    try {
      cancellation.throwIfCancelled();
      final env = await repository.environment();
      if (!repository.environmentReady(env)) {
        throw const WorkspaceFailure('environmentMissing', '请先安装 Ubuntu 环境');
      }
      final aptProfiles = <DependencyProfile>[
        for (final profile in selectedProfiles)
          if ((!profile.isManagedBinary && profile.packages.isNotEmpty) ||
              await _needsRuntimeApt(profile, env.rootPath!))
            profile,
      ];
      final rootfsDir = Directory(env.rootPath!);
      final temporaryRoot = Directory(p.join(env.rootPath!, 'tmp'));
      if (!await temporaryRoot.exists() ||
          await temporaryRoot.resolveSymbolicLinks() != temporaryRoot.path) {
        throw const WorkspaceFailure('invalidPath', 'Ubuntu 临时目录已改变，请检查环境');
      }
      scratch = Directory(p.join(temporaryRoot.path, p.posix.basename(cwd)));
      await scratch.create();
      await driver.beginTask(owner, taskLabel);

      final region =
          mirrorRegion ??
          await _resolveRegion(rootfsDir, activeDio, cancellation);
      cancellation.throwIfCancelled();
      await RuntimeMirrorConfig.ensurePackageManagerMirrors(rootfsDir, region);

      if (aptProfiles.isNotEmpty) {
        await _run(
          owner,
          env.rootPath!,
          cwd,
          DependencyStep.repairing,
          aptProfiles,
          cancellation,
          onOutput,
        );
      }

      var managedReleases = const <String, ManagedBinaryRelease>{};
      if (aptProfiles.isNotEmpty) {
        await _run(
          owner,
          env.rootPath!,
          cwd,
          DependencyStep.updating,
          aptProfiles,
          cancellation,
          onOutput,
        );
      } else if (managedProfiles.isNotEmpty) {
        onOutput(DependencyStep.updating, DependencyStep.updating.description);
      }
      if (managedProfiles.isNotEmpty) {
        managedReleases = await resolveManagedReleases(
          managedProfiles,
          region,
          cancellation,
          (line) => onOutput(DependencyStep.updating, line),
          dio: activeDio,
        );
      }

      if (aptProfiles.isNotEmpty) {
        await _run(
          owner,
          env.rootPath!,
          cwd,
          DependencyStep.installing,
          aptProfiles,
          cancellation,
          onOutput,
        );
      } else if (managedProfiles.isNotEmpty) {
        onOutput(
          DependencyStep.installing,
          DependencyStep.installing.description,
        );
      }
      for (final profile in managedProfiles) {
        cancellation.throwIfCancelled();
        final release = managedReleases[profile.id];
        if (release == null) {
          throw WorkspaceFailure('releaseResolve', '缺少 ${profile.label} 安装清单');
        }
        await installManagedProfile(
          profile: profile,
          release: release,
          owner: owner,
          rootfs: env.rootPath!,
          guestCwd: cwd,
          hostScratch: scratch,
          cancellation: cancellation,
          onOutput: (line) => onOutput(DependencyStep.installing, line),
          dio: activeDio,
        );
      }

      // 版本按组提取，每组一个独立验证进程；时间统一为本轮完成时刻。
      final installedAt = DateTime.now();
      var latest = await repository.environment();
      if (!latest.ready || latest.rootPath != env.rootPath) {
        throw const WorkspaceFailure(
          'environmentChanged',
          '环境已变化，本次安装结果未记录，可重试',
        );
      }
      for (final profile in selectedProfiles) {
        cancellation.throwIfCancelled();
        final version = await _run(
          owner,
          env.rootPath!,
          cwd,
          DependencyStep.verifying,
          [profile],
          cancellation,
          onOutput,
        );
        latest = latest.withDependencies(
          profile.id,
          InstalledDependency(
            installedAt: installedAt,
            version: _firstLine(version),
          ),
        );
      }
      cancellation.throwIfCancelled();
      await repository.saveEnvironment(latest);
      return latest.installedDependencies;
    } finally {
      try {
        await driver.endTask(owner);
        if (scratch != null) {
          if (await scratch.parent.resolveSymbolicLinks() !=
              scratch.parent.path) {
            throw const WorkspaceFailure(
              'invalidPath',
              'Ubuntu 临时目录已改变，本次暂存文件未清理',
            );
          }
          final type = await FileSystemEntity.type(
            scratch.path,
            followLinks: false,
          );
          if (type == FileSystemEntityType.link) {
            await Link(scratch.path).delete();
          } else if (type == FileSystemEntityType.directory) {
            await scratch.delete(recursive: true);
          }
        }
      } finally {
        ownedDio?.close(force: true);
        await stops.cancel();
        repository.endDependencyChange();
      }
    }
  }

  Future<bool> _needsRuntimeApt(
    DependencyProfile profile,
    String rootfs,
  ) async {
    if (profile.runtimeAptPackages.isEmpty) return false;
    if (profile.requiredRootfsPaths.isEmpty) return true;
    for (final relativePath in profile.requiredRootfsPaths) {
      final target = File(p.join(rootfs, relativePath));
      if (!await target.exists()) return true;
    }
    return false;
  }

  Future<RuntimeMirrorRegion> _resolveRegion(
    Directory rootfsDir,
    Dio dio,
    RunCancellation cancellation,
  ) async {
    final token = CancelToken();
    cancellation.whenCancelled.then((_) {
      if (!token.isCancelled) token.cancel();
    });
    try {
      return await RuntimeMirrorConfig.resolveRegionForRootfs(
        rootfsDir,
        dio,
        cancelToken: token,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || cancellation.isCancelled) {
        throw const ToolCancelled();
      }
      return RuntimeMirrorRegion.global;
    }
  }

  /// 运行一步并返回该步 stdout 全文（用于验证步取版本）。
  Future<String> _run(
    String owner,
    String rootfs,
    String cwd,
    DependencyStep step,
    List<DependencyProfile> profiles,
    RunCancellation cancellation,
    void Function(DependencyStep, String) onOutput,
  ) async {
    final stdout = StringBuffer();
    cancellation.throwIfCancelled();
    onOutput(
      step,
      step == DependencyStep.verifying
          ? '正在${profiles.single.configureCommand == null ? '验证' : '配置并验证'} '
                '${profiles.single.label}'
          : step.description,
    );
    void line(bool stderr, String text) {
      if (text.trim().isEmpty) return;
      onOutput(step, text.trimRight());
      if (!stderr && step == DependencyStep.verifying) stdout.write('$text\n');
    }

    final pending = [StringBuffer(), StringBuffer()];
    void feed(bool stderr, String text) {
      final buffer = pending[stderr ? 1 : 0]..write(text);
      var body = buffer.toString();
      // apt 进度条以 \r 刷新；两种分隔都按整行切。
      while (true) {
        final newline = body.indexOf('\n');
        final carriage = body.indexOf('\r');
        var index = -1;
        if (newline >= 0 && (carriage < 0 || newline < carriage)) {
          index = newline;
        } else if (carriage >= 0) {
          index = carriage;
        }
        if (index < 0) break;
        final text = body.substring(0, index);
        body = body.substring(index + 1);
        if (text.isEmpty) continue;
        line(stderr, text);
      }
      buffer
        ..clear()
        ..write(body);
    }

    final decoders = [
      for (final stderr in [false, true])
        const Utf8Decoder(allowMalformed: true)
            .startChunkedConversion(_OutputSink((text) => feed(stderr, text))),
    ];

    cancellation.throwIfCancelled();
    final process = await driver.start(
      LinuxProcessSpec(
        ownerId: owner,
        processId: generateId(),
        rootfs: rootfs,
        executable: '/bin/sh',
        argv: ['-c', commandFor(step, profiles)],
        cwd: cwd,
        environment: {'DEBIAN_FRONTEND': 'noninteractive'},
        outputLimitBytes: DependencyInstaller.outputLimitBytes,
      ),
      (stderr, bytes) async => decoders[stderr ? 1 : 0].add(bytes),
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
    for (var index = 0; index < decoders.length; index++) {
      decoders[index].close();
      line(index == 1, pending[index].toString());
    }
    cancellation.throwIfCancelled();
    if (event.cancelled) throw const ToolCancelled();
    final failed =
        event.exitCode != 0 ||
        event.signal != null ||
        event.error != null ||
        event.timedOut ||
        event.outputLimitExceeded;
    if (step == DependencyStep.repairing) {
      if (failed) {
        AppLogger.error(
          'dpkg 修复未成功 exit=${event.exitCode} signal=${event.signal} '
          'timedOut=${event.timedOut}',
        );
        line(false, '警告：dpkg 修复未完全成功，继续尝试安装');
      }
      return '';
    }
    if (failed) {
      if (event.timedOut && step != DependencyStep.verifying) {
        throw const WorkspaceFailure('aptTimeout', '安装超时，可重试；已安装内容保留');
      }
      AppLogger.error(
        '依赖安装步骤失败 step=${step.name} exit=${event.exitCode} '
        'profiles=${profiles.map((profile) => profile.id).join(',')} '
        'signal=${event.signal} outputLimit=${event.outputLimitExceeded}',
      );
      throw switch (step) {
        DependencyStep.updating => const WorkspaceFailure(
          'aptUpdate',
          '软件源更新失败，请检查网络后重试',
        ),
        DependencyStep.installing => const WorkspaceFailure(
          'aptInstall',
          '依赖安装失败，可重试；已安装内容保留',
        ),
        _ => WorkspaceFailure(
          'verifyFailed',
          _verificationFailure(profiles.single, event),
        ),
      };
    }
    return stdout.toString();
  }

  static String _verificationFailure(
    DependencyProfile profile,
    LinuxProcessEvent event,
  ) {
    final reasons = [
      if (event.timedOut) '命令超时',
      if (event.outputLimitExceeded) '输出超限',
      if (event.signal != null) '信号 ${event.signal}',
      if (event.exitCode != null && event.exitCode != 0)
        '退出码 ${event.exitCode}',
      if (event.error != null) '进程异常',
    ];
    final status = reasons.isEmpty ? '' : '（${reasons.join('、')}）';
    final action = profile.configureCommand == null ? '验证' : '配置或验证';
    return '${profile.label}$action未通过$status；已安装内容保留，请查看输出后重试';
  }

  static String? _firstLine(String text) {
    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return null;
  }
}

class _OutputSink implements Sink<String> {
  _OutputSink(this.onText);
  final void Function(String) onText;
  @override
  void add(String data) => onText(data);
  @override
  void close() {}
}
