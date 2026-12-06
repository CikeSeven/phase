import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/id.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/tool_call_record.dart';
import 'command_api.g.dart';
import 'command_channel_driver.dart';

class RootCommandDialog extends StatefulWidget {
  const RootCommandDialog({
    required this.driver,
    this.channel = ExecutionChannel.app,
    this.uid,
    super.key,
  });

  final CommandChannelDriver driver;
  final ExecutionChannel channel;
  final int? uid;

  @override
  State<RootCommandDialog> createState() => _RootCommandDialogState();
}

class _RootCommandDialogState extends State<RootCommandDialog> {
  final _command = TextEditingController();
  ShellExecutionResult? _result;
  String? _error;
  String? _activeId;
  bool _running = false;
  bool _stopping = false;

  @override
  void dispose() {
    _command.dispose();
    super.dispose();
  }

  String get _channelLabel => switch (widget.channel) {
    ExecutionChannel.root => 'Root · UID 0',
    ExecutionChannel.shizuku =>
      widget.uid == null ? 'Shizuku' : 'Shizuku · UID ${widget.uid}',
    _ => 'Android · 应用权限',
  };

  Future<void> _execute() async {
    final command = _command.text;
    if (_running || command.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    final id = 'manual-${generateId()}';
    setState(() {
      _running = true;
      _activeId = id;
      _result = null;
      _error = null;
    });
    try {
      final result = await widget.driver.executeShell(
        ShellExecutionRequest(
          id: id,
          channel: widget.channel.name,
          command: command,
          timeoutMs: 60000,
        ),
      );
      if (mounted) {
        setState(() {
          _result = result;
          if (result.status == 'error' && result.errorMessage != null) {
            _error = result.errorMessage;
          }
        });
      }
    } on Failure catch (error) {
      if (mounted) setState(() => _error = error.userMessage);
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _stopping = false;
          _activeId = null;
        });
      }
    }
  }

  Future<void> _stop() async {
    final id = _activeId;
    if (!_running || _stopping || id == null) return;
    setState(() => _stopping = true);
    await widget.driver.cancelShell(id);
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isRoot = widget.channel == ExecutionChannel.root;
    final result = _result;
    final status = switch (result?.status) {
      'cancelled' => '已停止',
      'timedOut' => '执行超时（60 秒）',
      'error' => '执行失败',
      'exited' => '退出码 ${result!.exitCode}',
      _ when _stopping => '正在停止…',
      _ when _running => '正在执行命令…',
      _ => null,
    };
    final combinedOutput = result == null
        ? ''
        : [
            if (result.stdout.trimRight().isNotEmpty) result.stdout.trimRight(),
            if (result.stderr.trimRight().isNotEmpty) result.stderr.trimRight(),
          ].join('\n');

    return PopScope(
      canPop: !_running,
      child: AppDialog(
        title: '手动执行命令',
        description: '当前通道：$_channelLabel',
        icon: LucideIcons.terminal,
        tone: isRoot ? AppTone.error : AppTone.primary,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.m,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const QiaoyueFieldLabel('Android Shell 命令'),
                TextField(
                  controller: _command,
                  enabled: !_running,
                  minLines: 2,
                  maxLines: 6,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  keyboardType: TextInputType.multiline,
                  style: QiaoyueTypography.mono(
                    fontSize: 13.5,
                    height: 20,
                    color: qy.ink,
                  ),
                  decoration: const InputDecoration(hintText: 'id'),
                ),
              ],
            ),
            if (status != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  status,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: qy.ink2,
                  ),
                ),
              ),
            if (_error case final error?)
              Semantics(liveRegion: true, child: QiaoyueFieldError(error)),
            if (result != null && result.status != 'error') ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: qy.term,
                  borderRadius: AppRadius.innerAll,
                  border: Border.all(color: qy.termLine),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      combinedOutput.isEmpty ? '（无输出）' : combinedOutput,
                      style: QiaoyueTypography.mono(
                        fontSize: 12.5,
                        height: 18,
                        color: qy.termInk,
                      ),
                    ),
                  ),
                ),
              ),
              if (result.truncated)
                Text(
                  '输出已截断（单流上限 256 KiB）',
                  style: TextStyle(fontSize: 12, color: qy.ink2),
                ),
            ],
          ],
        ),
        actions: [
          if (_running)
            TextButton(
              onPressed: _stopping ? null : _stop,
              child: const Text('停止'),
            )
          else
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ValueListenableBuilder(
            valueListenable: _command,
            builder: (context, value, _) => FilledButton(
              style: isRoot
                  ? AppControlStyle.dangerPrimary(context, compact: true)
                  : AppControlStyle.inkPrimary(context, compact: true),
              onPressed: _running || value.text.trim().isEmpty
                  ? null
                  : _execute,
              child: Text(isRoot ? '以 Root 执行' : '执行'),
            ),
          ),
        ],
      ),
    );
  }
}
