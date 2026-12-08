import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/mcp_capabilities.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../tools/tool.dart';
import 'mcp_management_service.dart';

/// 聊天输入框 MCP 提示词模板选择器：浏览已发现的 MCP Prompts，填写参数后调用 `prompts/get` 并插入正文。
Future<String?> showMcpPromptPickerSheet(
  BuildContext context, {
  Set<String>? allowedServerIds,
}) {
  return showAppOptionSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => _McpPromptPickerSheet(allowedServerIds: allowedServerIds),
  );
}

class _McpPromptPickerSheet extends ConsumerStatefulWidget {
  const _McpPromptPickerSheet({this.allowedServerIds});

  final Set<String>? allowedServerIds;

  @override
  ConsumerState<_McpPromptPickerSheet> createState() =>
      _McpPromptPickerSheetState();
}

class _McpPromptPickerSheetState extends ConsumerState<_McpPromptPickerSheet> {
  bool _fetching = false;
  String? _error;

  Future<void> _selectPrompt(McpServerEntry entry, McpPrompt prompt) async {
    if (_fetching) return;
    Map<String, String> argValues = const {};
    if (prompt.arguments.isNotEmpty) {
      final filled = await _showArgumentDialog(prompt);
      if (filled == null || !mounted) return;
      argValues = filled;
    }
    setState(() {
      _fetching = true;
      _error = null;
    });
    try {
      final service = await ref.read(mcpManagementServiceProvider.future);
      final result = await service.fetchPrompt(
        entry.profile.id,
        prompt.name,
        argValues,
        RunCancellation(),
      );
      if (!mounted) return;
      final rendered = result.renderForInput();
      if (rendered.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: const Text('该提示词未返回文本内容')));
        return;
      }
      Navigator.pop(context, rendered);
    } on Failure catch (failure) {
      if (mounted) setState(() => _error = failure.userMessage);
    } on Object {
      if (mounted) setState(() => _error = '获取 MCP 提示词失败，检查服务连接后重试');
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  Future<Map<String, String>?> _showArgumentDialog(McpPrompt prompt) async {
    final controllers = {
      for (final arg in prompt.arguments) arg.name: TextEditingController(),
    };
    String? validationError;
    try {
      return await showAppDialog<Map<String, String>>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setLocalState) {
            final qy = dialogContext.qy;
            return AppDialog(
              title: prompt.displayName,
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (prompt.description != null &&
                        prompt.description!.trim().isNotEmpty) ...[
                      Text(
                        prompt.description!.trim(),
                        style: TextStyle(
                          fontSize: 13,
                          height: 19 / 13,
                          color: qy.ink2,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (validationError != null) ...[
                      QiaoyueFieldError(validationError!),
                      const SizedBox(height: 10),
                    ],
                    for (final arg in prompt.arguments) ...[
                      QiaoyueFieldLabel(arg.name, requiredField: arg.required),
                      TextField(
                        controller: controllers[arg.name],
                        decoration: InputDecoration(
                          hintText: arg.description ?? '输入 ${arg.name}',
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('取消'),
                ),
                FilledButton(
                  style: AppControlStyle.inkPrimary(
                    dialogContext,
                    compact: true,
                  ),
                  onPressed: () {
                    for (final arg in prompt.arguments) {
                      if (arg.required &&
                          controllers[arg.name]!.text.trim().isEmpty) {
                        setLocalState(
                          () => validationError = '填写必填参数「${arg.name}」',
                        );
                        return;
                      }
                    }
                    Navigator.pop(dialogContext, {
                      for (final arg in prompt.arguments)
                        if (controllers[arg.name]!.text.trim().isNotEmpty)
                          arg.name: controllers[arg.name]!.text.trim(),
                    });
                  },
                  child: const Text('插入提示词'),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      for (final controller in controllers.values) {
        controller.dispose();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final servers = ref.watch(mcpServersProvider).value ?? const [];
    final allowed = widget.allowedServerIds;
    final items = <(McpServerEntry, McpPrompt)>[
      for (final entry in servers)
        if (entry.profile.enabled &&
            !entry.profile.deleting &&
            (allowed == null ||
                allowed.isEmpty ||
                allowed.contains(entry.profile.id)))
          for (final prompt in entry.prompts) (entry, prompt),
    ];

    return AppSheet(
      title: 'MCP 提示词模板',
      fitContent: true,
      scrollableChild: true,
      titleTrailing: _fetching
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null) ...[
              QiaoyueFieldError(_error!),
              const SizedBox(height: 12),
            ],
            if (items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: AppEmptyState(
                  icon: LucideIcons.messageSquareCode,
                  title: '暂无可用 MCP 提示词',
                  message: '在扩展设置中检查支持 Prompts 能力的 MCP 服务连接后即可在此选用。',
                ),
              )
            else
              QiaoyueGroupedCard(
                children: [
                  for (final (entry, prompt) in items)
                    QiaoyueSettingsRow(
                      icon: LucideIcons.messageSquareCode,
                      title: prompt.displayName,
                      subtitle: [
                        entry.profile.name,
                        if (prompt.arguments.isNotEmpty)
                          '${prompt.arguments.length} 个参数',
                        if (prompt.description != null &&
                            prompt.description!.trim().isNotEmpty)
                          prompt.description!.trim(),
                      ].join(' · '),
                      showChevron: false,
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: qy.tag,
                          borderRadius: AppRadius.tagAll,
                        ),
                        child: Text(
                          '插入',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: qy.ink3,
                          ),
                        ),
                      ),
                      onTap: _fetching
                          ? null
                          : () => _selectPrompt(entry, prompt),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
