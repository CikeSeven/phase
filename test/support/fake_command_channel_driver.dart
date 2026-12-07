import 'dart:async';

import 'package:phase/core/error/failure.dart';
import 'package:phase/features/commands/command_api.g.dart';
import 'package:phase/features/commands/command_channel_driver.dart';

/// 测试用 Android 命令通道替身，避免在纯单元测试中初始化 Pigeon 平台通道。
class FakeCommandChannelDriver implements CommandChannelDriver {
  final _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<void> setEnabled(List<String> channels) async {}

  @override
  Future<List<CommandChannelStatus>> status() async => const [];

  @override
  Future<void> authorize(String channel) async {}

  @override
  Future<void> initialize(String channel) async {}

  @override
  Future<void> openSettings(String channel) async {}

  @override
  Future<void> authorizeRoot() async {}

  @override
  Future<ShellExecutionResult> executeShell(
    ShellExecutionRequest request,
  ) async {
    throw const CommandChannelFailure('unsupported', '测试环境未启用 Android 命令通道');
  }

  @override
  Future<void> cancelShell(String id) async {}

  @override
  void statusChanged() {
    if (!_changes.isClosed) _changes.add(null);
  }

  @override
  Future<void> dispose() => _changes.close();
}
