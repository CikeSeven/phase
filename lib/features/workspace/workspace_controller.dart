import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/datasources/local/settings_storage.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../tools/tool.dart';
import 'dependency_controller.dart';
import 'linux_installer.dart';
import 'process_driver.dart';
import 'process_api.g.dart';

part 'workspace_controller.g.dart';

@Riverpod(keepAlive: true, dependencies: [settingsStorage])
class UbuntuRootChroot extends _$UbuntuRootChroot {
  @override
  bool build() => ref.watch(settingsStorageProvider).readUbuntuRootChroot();

  Future<void> setEnabled(bool enabled) async {
    await ref.read(settingsStorageProvider).writeUbuntuRootChroot(enabled);
    if (!enabled &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      // 切回 PRoot 时归还 rootfs 属主，避免残留 root 文件阻塞后续读写或依赖安装。
      try {
        await LinuxProcessHostApi().fixRootfsOwnership();
      } on Object {
        // 非致命：回退 PRoot 仍可继续。
      }
    }
    if (ref.mounted) state = enabled;
  }
}

@riverpod
Future<LinuxPlatformInfo> linuxPlatformInfo(Ref ref) =>
    ref.watch(processDriverProvider).info();

@riverpod
Stream<RuntimeEnvironment> runtimeEnvironment(Ref ref) async* {
  yield* (await ref.watch(workspaceRepositoryProvider.future))
      .watchEnvironment();
}

class EnvironmentOperation {
  const EnvironmentOperation({
    this.busy = false,
    this.phase,
    this.bytes = 0,
    this.total,
    this.error,
    this.phaseStartedAt,
    this.lastProgressAt,
    this.uninstalling = false,
  });
  final bool busy;
  final EnvironmentPhase? phase;
  final int bytes;
  final int? total;
  final String? error;
  final DateTime? phaseStartedAt;
  final DateTime? lastProgressAt;
  final bool uninstalling;
}

@Riverpod(keepAlive: true)
class EnvironmentController extends _$EnvironmentController {
  RunCancellation? _cancellation;
  @override
  EnvironmentOperation build() {
    ref.onDispose(() => _cancellation?.cancel());
    return const EnvironmentOperation();
  }

  void cancel() => _cancellation?.cancel();
  Future<void> install() => _operate(false);
  Future<void> uninstall() => _operate(true);
  Future<void> _operate(bool uninstall) async {
    if (state.busy || ref.read(dependencyControllerProvider).busy) return;
    final dependencies = ref.read(dependencyControllerProvider.notifier);
    dependencies.reset();
    final cancellation = RunCancellation();
    _cancellation = cancellation;
    final driver = ref.read(processDriverProvider);
    final owner = uninstall ? null : 'install-${generateId()}';
    final stops = owner == null
        ? null
        : driver.stops.listen((id) {
            if (id == owner) cancellation.cancel();
          });
    state = EnvironmentOperation(
      busy: true,
      uninstalling: uninstall,
      phaseStartedAt: DateTime.now(),
    );
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
      ),
    );
    try {
      try {
        final repository = await ref.read(workspaceRepositoryProvider.future);
        if (!ref.mounted) return;
        cancellation.throwIfCancelled();
        final installer = LinuxInstaller(
          repository,
          driver,
          dio,
          taskOwner: owner,
        );
        if (uninstall) {
          ref.read(runtimeUpdatesControllerProvider.notifier).clear();
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
            try {
              await LinuxProcessHostApi().fixRootfsOwnership();
            } on Object {
              // 未启用 Root 时忽略。
            }
          }
          await installer.uninstall();
        } else {
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
            final current = await repository.environment();
            if (!current.ready) {
              try {
                await LinuxProcessHostApi().fixRootfsOwnership();
              } on Object {
                // 未启用 Root 时忽略。
              }
            }
          }
          var last = DateTime.fromMillisecondsSinceEpoch(0);
          await installer.install(cancellation, (phase, bytes, total) {
            // Keep the final check visible until commit and cleanup both finish.
            if (phase == EnvironmentPhase.ready) return;
            final now = DateTime.now();
            if (ref.mounted &&
                (state.phase != phase ||
                    now.difference(last).inMilliseconds >= 100 ||
                    bytes == total)) {
              state = EnvironmentOperation(
                busy: true,
                phase: phase,
                bytes: bytes,
                total: total,
                phaseStartedAt: state.phase == phase
                    ? state.phaseStartedAt
                    : now,
                lastProgressAt: now,
              );
              last = now;
            }
          });
          if (!ref.mounted) return;
          // rootfs 已提交后独立安装依赖；失败只保留修复入口，不回滚 Ubuntu。
          state = const EnvironmentOperation(
            busy: true,
            phase: EnvironmentPhase.ready,
          );
          await dependencies.installWithCancellation(
            cancellation,
            taskOwner: owner,
          );
        }
      } finally {
        try {
          // 依赖尚未派发或 provider 已销毁时，也释放跨阶段保留的前台任务。
          if (owner != null) await driver.endTask(owner);
        } finally {
          await stops?.cancel();
        }
      }
      if (ref.mounted) state = const EnvironmentOperation();
    } on ToolCancelled {
      if (ref.mounted) {
        state = const EnvironmentOperation(error: '已取消环境安装，已有工作区保留');
      }
    } catch (error) {
      if (ref.mounted) {
        state = EnvironmentOperation(
          error: error is Failure ? error.userMessage : '环境操作失败，请重试',
        );
      }
    } finally {
      _cancellation = null;
      dio.close(force: true);
    }
  }
}
