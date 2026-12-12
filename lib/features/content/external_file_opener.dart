import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../core/media/media_file_types.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../data/models/attachment.dart';
import '../execution/execution_api.g.dart';

/// 调用系统「用其他应用打开」本地文件的跨平台服务。
///
/// - 输入：待打开的本地 [File]、展示名与 MIME 类型。
/// - 输出：[ExternalFileOpenOutcome] 结构化结果（已调起 / 无可用应用 / 文件不存在 / 路径受限 / 失败）。
/// - 副作用：Android 经 `ExecutionSetupApi.openFileExternally` 与只读 `PhaseExternalFileProvider`
///   拉起系统 `ACTION_VIEW` 选择器；桌面端调用系统默认打开器。

enum ExternalFileOpenStatus {
  opened,
  noAppFound,
  fileNotFound,
  invalidPath,
  failed,
}

@immutable
class ExternalFileOpenOutcome {
  const ExternalFileOpenOutcome({required this.status, this.message});

  final ExternalFileOpenStatus status;
  final String? message;

  bool get isOpened => status == ExternalFileOpenStatus.opened;
}

/// 平台外部文件打开适配器，供测试注入确定性结果。
abstract interface class ExternalFileOpenerPlatform {
  Future<ExternalFileOpenOutcome> openFile({
    required File file,
    required String fileName,
    required String mimeType,
  });
}

@visibleForTesting
ExternalFileOpenerPlatform? debugExternalFileOpenerOverride;

class _DefaultExternalFileOpenerPlatform implements ExternalFileOpenerPlatform {
  const _DefaultExternalFileOpenerPlatform();

  ExternalFileOpenOutcome _mapPigeonResult(ExternalOpenResult result) =>
      switch (result.status) {
        ExternalOpenStatus.opened => const ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.opened,
        ),
        ExternalOpenStatus.noAppFound => ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.noAppFound,
          message: result.message ?? '未找到可打开此文件的应用',
        ),
        ExternalOpenStatus.fileNotFound => ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.fileNotFound,
          message: result.message ?? '文件已不存在，可能已被移动或删除',
        ),
        ExternalOpenStatus.invalidPath => ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.invalidPath,
          message: result.message ?? '文件不在允许外部打开的目录内',
        ),
        ExternalOpenStatus.failed => ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.failed,
          message: result.message ?? '调用其他应用打开失败，请重试',
        ),
      };

  @override
  Future<ExternalFileOpenOutcome> openFile({
    required File file,
    required String fileName,
    required String mimeType,
  }) async {
    try {
      if (!await file.exists()) {
        return const ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.fileNotFound,
          message: '文件已不存在，可能已被移动或删除',
        );
      }
      final safeName = p.basename(fileName).trim().isEmpty
          ? p.basename(file.path)
          : p.basename(fileName);
      final resolvedMime = resolveMediaMimeType(mimeType, safeName);
      if (Platform.isAndroid) {
        final result = await ExecutionSetupApi().openFileExternally(
          file.path,
          safeName,
          resolvedMime,
        );
        return _mapPigeonResult(result);
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [file.path]);
        return const ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.opened,
        );
      }
      if (Platform.isMacOS) {
        await Process.start('open', [file.path]);
        return const ExternalFileOpenOutcome(
          status: ExternalFileOpenStatus.opened,
        );
      }
      final launched = await launchUrl(
        Uri.file(file.path),
        mode: LaunchMode.externalApplication,
      );
      return launched
          ? const ExternalFileOpenOutcome(status: ExternalFileOpenStatus.opened)
          : const ExternalFileOpenOutcome(
              status: ExternalFileOpenStatus.noAppFound,
              message: '未找到可打开此文件的应用',
            );
    } on PlatformException catch (error) {
      return ExternalFileOpenOutcome(
        status: ExternalFileOpenStatus.failed,
        message: error.message?.trim().isNotEmpty == true
            ? error.message
            : '调用其他应用打开失败，请重试',
      );
    } on ProcessException {
      return const ExternalFileOpenOutcome(
        status: ExternalFileOpenStatus.noAppFound,
        message: '当前系统缺少默认文件打开器',
      );
    } on FileSystemException {
      return const ExternalFileOpenOutcome(
        status: ExternalFileOpenStatus.failed,
        message: '无法访问该本地文件',
      );
    }
  }
}

ExternalFileOpenerPlatform get _platform =>
    debugExternalFileOpenerOverride ??
    const _DefaultExternalFileOpenerPlatform();

/// 用其他应用打开本地文件。
Future<ExternalFileOpenOutcome> openLocalFileExternally({
  required File file,
  required String fileName,
  required String mimeType,
}) => _platform.openFile(file: file, fileName: fileName, mimeType: mimeType);

/// 统一执行「用其他应用打开 + 失败反馈」。成功返回 `true`。
Future<bool> openFileExternallyWithFeedback(
  BuildContext context,
  Attachment attachment,
) async {
  final outcome = await openLocalFileExternally(
    file: File(attachment.localPath),
    fileName: attachment.name,
    mimeType: attachment.mimeType,
  );
  if (!context.mounted) return outcome.isOpened;
  if (!outcome.isOpened) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        buildAppSnackBar(content: Text(outcome.message ?? '无法使用其他应用打开该文件')),
      );
  }
  return outcome.isOpened;
}
