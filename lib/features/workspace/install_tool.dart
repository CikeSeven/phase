import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/workspace.dart';
import '../../../data/repositories/workspace_repository.dart';
import '../tools/tool.dart';
import 'dependency_installer.dart';
import 'dependency_profiles.dart';
import 'process_driver.dart';

/// 模型侧的托管依赖安装：与设置页共用同一白名单与互斥，
/// 一次装齐全部依赖组；保留独立工具调用，与 shell 共用命令权限类别。
class InstallTool extends Tool {
  const InstallTool({
    this.workspace,
    this.repository,
    this.driver,
    this.installer,
  });
  final WorkspaceSnapshot? workspace;
  final WorkspaceRepository? repository;
  final ProcessDriver? driver;
  final DependencyInstaller? installer;
  @override
  String get name => 'install_packages';
  @override
  String get policyKey => commandExecutionPolicyKey;
  @override
  String get description =>
      '在 Ubuntu 环境安装或升级完整开发依赖并记录版本：python3、pip、venv、uv/uvx、'
      'Node.js（最新 Active LTS）、npm、npx、git 与 ripgrep，并同步写入地区软件源镜像配置。'
      '已安装内容跨会话持久保留，重复调用可安全刷新版本。';
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'additionalProperties': false,
  };
  @override
  Set<String> get requiredCapabilities => const {'linux_process'};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;
  @override
  String describeAction(Map<String, dynamic> arguments) =>
      'Ubuntu ${workspace?.environmentRevision ?? "24.04 ARM64"} · ${workspace?.name ?? "会话工作区"}\n'
      '安装全部开发依赖：${DependencyProfile.completePackages}';

  @override
  String? validateArguments(Map<String, dynamic> arguments) =>
      arguments.isEmpty ? null : '该工具不需要参数';

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final binding = workspace;
    if (binding == null ||
        !binding.linuxAvailable ||
        repository == null ||
        driver == null) {
      return const ToolOutcome.failure(
        '请先在设置中安装 Ubuntu 环境',
        errorCode: 'environmentMissing',
      );
    }
    final tail = <String>[];
    try {
      final resolved = installer ?? DependencyInstaller(repository!, driver!);
      final records = await resolved.install(cancellation, (step, line) {
        tail.add(
          '${switch (step) {
            DependencyStep.repairing => '修复',
            DependencyStep.updating => '更新',
            DependencyStep.installing => '安装',
            DependencyStep.verifying => '验证',
          }}: $line',
        );
        if (tail.length > 5) tail.removeAt(0);
      });
      return ToolOutcome.success(
        jsonEncode({
          'profiles': [
            for (final profile in DependencyProfile.all)
              {
                'id': profile.id,
                'label': profile.label,
                'version': records[profile.id]?.version,
              },
          ],
          'outputTail': tail,
          'knownEffects': '已安装内容持久保留在环境中',
        }),
      );
    } on ToolCancelled {
      return const ToolOutcome.cancelled('安装已取消，已安装内容保留');
    } on WorkspaceFailure catch (error) {
      return ToolOutcome.failure(error.userMessage, errorCode: error.code);
    }
  }
}
