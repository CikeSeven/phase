import 'dart:io';

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../tools/tool.dart';
import 'dependency_installer.dart';
import 'dependency_profiles.dart';
import 'process_driver.dart';
import 'runtime_mirror_config.dart';
import 'runtime_release_resolver.dart';

part 'dependency_controller.g.dart';

class DependencyOperation {
  const DependencyOperation({
    this.busy = false,
    this.title = '开发依赖',
    this.step,
    this.logTail = const [],
    this.error,
    this.failed = false,
    this.stepStartedAt,
    this.lastOutputAt,
  });
  final bool busy;
  final String title;
  final DependencyStep? step;
  final List<String> logTail;
  final String? error;
  final DateTime? stepStartedAt;
  final DateTime? lastOutputAt;

  /// 最近一次失败可原样重试；重试重发同一依赖组。
  final bool failed;
}

class RuntimeUpdatesState {
  const RuntimeUpdatesState({
    this.checking = false,
    this.checkedAt,
    this.availableVersions = const {},
    this.error,
  });

  final bool checking;
  final DateTime? checkedAt;
  final Map<String, String> availableVersions;
  final String? error;

  String? latestVersionFor(String profileId) => availableVersions[profileId];

  /// 某个依赖组当前是否需要升级（远端存在更高版本，或 Node.js 为旧版 < 22）。
  bool isProfileUpgradable(
    DependencyProfile profile,
    Map<String, InstalledDependency> records,
  ) {
    final installed = records[profile.id]?.version;
    if (installed == null) return false;
    final latest = availableVersions[profile.id];
    if (latest != null &&
        RuntimeVersionPolicy.isUpdateAvailable(installed, latest)) {
      return true;
    }
    if (profile.installSource == DependencyInstallSource.managedNodeLts &&
        RuntimeVersionPolicy.isLegacyNodeVersion(installed)) {
      return true;
    }
    return false;
  }

  List<DependencyProfile> upgradableBaseProfiles(
    Map<String, InstalledDependency> records,
  ) => [
    for (final profile in DependencyProfile.base)
      if (isProfileUpgradable(profile, records)) profile,
  ];
}

@Riverpod(keepAlive: true)
class DependencyController extends _$DependencyController {
  RunCancellation? _cancellation;
  @override
  DependencyOperation build() {
    ref.onDispose(() => _cancellation?.cancel());
    return const DependencyOperation();
  }

  void cancel() => _cancellation?.cancel();
  void reset() {
    if (!state.busy) state = const DependencyOperation();
  }

  Future<void> install() => installWithCancellation(RunCancellation());

  Future<void> installSelected({
    required List<DependencyProfile> profiles,
    required String title,
  }) => installWithCancellation(
    RunCancellation(),
    profiles: profiles,
    title: title,
  );

  /// Ubuntu 安装与后续依赖共用取消信号，阶段切换不丢失停止请求。
  Future<void> installWithCancellation(
    RunCancellation cancellation, {
    String? taskOwner,
    List<DependencyProfile>? profiles,
    String title = '开发依赖',
  }) async {
    if (state.busy) return;
    _cancellation = cancellation;
    state = DependencyOperation(busy: true, title: title);
    try {
      final repository = await ref.read(workspaceRepositoryProvider.future);
      if (!ref.mounted) return;
      cancellation.throwIfCancelled();
      final installer = DependencyInstaller(
        repository,
        ref.read(processDriverProvider),
        taskOwner: taskOwner,
      );
      await installer.install(
        cancellation,
        (step, line) {
          if (!ref.mounted) return;
          final now = DateTime.now();
          final lines = [if (state.step == step) ...state.logTail, line];
          state = DependencyOperation(
            busy: true,
            title: title,
            step: step,
            logTail: lines
                .skip((lines.length - 5).clamp(0, lines.length))
                .toList(),
            stepStartedAt: state.step == step ? state.stepStartedAt : now,
            lastOutputAt: now,
          );
        },
        profiles: profiles,
        taskLabel: '安装$title',
      );
      if (ref.mounted) state = const DependencyOperation();
    } on ToolCancelled {
      if (ref.mounted) {
        state = DependencyOperation(
          title: title,
          step: state.step,
          logTail: state.logTail,
          error: '已取消安装，已安装内容保留',
          failed: true,
          stepStartedAt: state.stepStartedAt,
          lastOutputAt: state.lastOutputAt,
        );
      }
    } catch (error) {
      if (ref.mounted) {
        state = DependencyOperation(
          title: title,
          step: state.step,
          logTail: state.logTail,
          error: error is Failure ? error.userMessage : '依赖安装失败，请重试',
          failed: true,
          stepStartedAt: state.stepStartedAt,
          lastOutputAt: state.lastOutputAt,
        );
      }
    } finally {
      _cancellation = null;
    }
  }
}

@Riverpod(keepAlive: true)
class RuntimeUpdatesController extends _$RuntimeUpdatesController {
  RunCancellation? _cancellation;

  @override
  RuntimeUpdatesState build() {
    ref.onDispose(() => _cancellation?.cancel());
    return const RuntimeUpdatesState();
  }

  void clear() {
    _cancellation?.cancel();
    _cancellation = null;
    state = const RuntimeUpdatesState();
  }

  /// 检查托管运行时（Node.js 最新 Active LTS 与 uv 最新稳定版）是否有可用更新。
  Future<void> checkForUpdates({
    Dio? dio,
    RuntimeReleaseResolver? resolver,
    RuntimeMirrorRegion? mirrorRegion,
  }) async {
    if (state.checking) return;
    final cancellation = RunCancellation();
    _cancellation = cancellation;
    state = RuntimeUpdatesState(
      checking: true,
      checkedAt: state.checkedAt,
      availableVersions: state.availableVersions,
    );
    final ownedDio = dio == null
        ? Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 25),
            ),
          )
        : null;
    final activeDio = dio ?? ownedDio!;
    try {
      final repository = await ref.read(workspaceRepositoryProvider.future);
      if (!ref.mounted) return;
      final env = await repository.environment();
      if (!repository.environmentReady(env)) {
        throw const WorkspaceFailure(
          'environmentMissing',
          'Ubuntu 环境未就绪，无法检查更新',
        );
      }
      final token = CancelToken();
      cancellation.whenCancelled.then((_) {
        if (!token.isCancelled) token.cancel();
      });
      final region =
          mirrorRegion ??
          await RuntimeMirrorConfig.resolveRegionForRootfs(
            Directory(env.rootPath!),
            activeDio,
            cancelToken: token,
          );
      cancellation.throwIfCancelled();
      final releaseResolver =
          resolver ??
          RuntimeReleaseResolver(activeDio, enableFallbackManifest: false);
      final results = await Future.wait([
        releaseResolver.resolveLatestNodeLts(
          region,
          cancellation: cancellation,
          allowFallback: false,
        ),
        releaseResolver.resolveLatestUv(
          region,
          cancellation: cancellation,
          allowFallback: false,
        ),
      ]);
      if (!ref.mounted) return;
      state = RuntimeUpdatesState(
        checking: false,
        checkedAt: DateTime.now(),
        availableVersions: {
          for (final release in results) release.id: release.version,
        },
      );
    } on ToolCancelled {
      if (ref.mounted) {
        state = RuntimeUpdatesState(
          checking: false,
          checkedAt: state.checkedAt,
          availableVersions: state.availableVersions,
        );
      }
    } catch (error) {
      if (ref.mounted) {
        state = RuntimeUpdatesState(
          checking: false,
          checkedAt: state.checkedAt,
          availableVersions: state.availableVersions,
          error: error is Failure
              ? error.userMessage
              : '无法获取最新版本信息，现有环境不受影响，请检查网络后重试',
        );
      }
    } finally {
      ownedDio?.close(force: true);
      if (identical(_cancellation, cancellation)) {
        _cancellation = null;
      }
    }
  }
}
