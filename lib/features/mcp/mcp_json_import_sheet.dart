import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../chat/active_conversation.dart';
import '../chat/chat_providers.dart';
import 'mcp_config_import.dart';
import 'mcp_management_service.dart';

const _mcpJsonHint = '''{
  "mcpServers": {
    "filesystem": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-filesystem", "/workspace"]
    }
  }
}''';

/// 打开标准 `mcpServers` JSON 粘贴导入底板；返回成功导入的服务数量。
Future<int?> showMcpJsonImportSheet(BuildContext context) =>
    showAppOptionSheet<int>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const McpJsonImportSheet(),
    );

/// 粘贴标准 `mcpServers` JSON 并批量导入 MCP 服务。
///
/// 输入：用户粘贴的 JSON 文本及可选的「同步启用到当前助手」开关。
/// 输出：通过路由返回成功导入的服务条数。
/// 副作用：调用 [McpManagementService.importFromJson] 保存配置与加密凭据。
class McpJsonImportSheet extends ConsumerStatefulWidget {
  const McpJsonImportSheet({super.key});

  @override
  ConsumerState<McpJsonImportSheet> createState() => _McpJsonImportSheetState();
}

class _McpJsonImportSheetState extends ConsumerState<McpJsonImportSheet> {
  final _controller = TextEditingController();
  List<ImportedMcpServer> _preview = const [];
  String? _parseError;
  String? _submitError;
  bool _bindCurrentAssistant = true;
  bool _submitting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _preview = const [];
        _parseError = null;
        _submitError = null;
      });
      return;
    }
    try {
      final parsed = parseMcpConfigImport(trimmed, acceptInlineSecrets: true);
      setState(() {
        _preview = parsed;
        _parseError = null;
        _submitError = null;
      });
    } on Failure catch (error) {
      setState(() {
        _preview = const [];
        _parseError = error.userMessage;
        _submitError = null;
      });
    }
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (!mounted || text == null || text.trim().isEmpty) return;
    _controller.text = text;
    _onChanged(text);
  }

  Future<void> _import() async {
    if (_submitting || _preview.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _submitError = null;
    });
    try {
      final active = ref.read(activeConversationProvider);
      final assistant = ref.read(currentAssistantProvider(active));
      final service = await ref.read(mcpManagementServiceProvider.future);
      final imported = await service.importFromJson(
        _controller.text,
        assistantId: _bindCurrentAssistant ? assistant?.id : null,
        bindToAssistant: _bindCurrentAssistant && assistant != null,
        acceptInlineSecrets: true,
      );
      if (mounted) {
        Navigator.of(context).pop(imported.length);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _submitError = error is Failure ? error.userMessage : '导入失败，请稍后重试';
          _submitting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final active = ref.watch(activeConversationProvider);
    final assistant = ref.watch(currentAssistantProvider(active));
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 12.5,
      height: 18,
      color: qy.ink,
      tabular: false,
    );

    return AppSheet(
      title: '从 JSON 导入 MCP',
      subtitle: '支持 Claude Desktop / Cursor 标准的 mcpServers 配置，敏感字段将自动加密存储。',
      footer: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              style: AppControlStyle.secondaryOutlined(context),
              onPressed: _submitting ? null : () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            flex: 2,
            child: FilledButton.icon(
              key: const ValueKey('mcp-json-import-submit'),
              style: AppControlStyle.inkPrimary(context),
              onPressed: _submitting || _preview.isEmpty ? null : _import,
              icon: _submitting
                  ? const AppLoadingIndicator.small()
                  : const Icon(LucideIcons.download, size: 17),
              label: Text(
                _preview.isEmpty ? '导入' : '导入 ${_preview.length} 个服务',
              ),
            ),
          ),
        ],
      ),
      child: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xl),
        children: [
          Row(
            children: [
              const Expanded(
                child: QiaoyueFieldLabel('JSON 配置', requiredField: true),
              ),
              TextButton.icon(
                key: const ValueKey('mcp-json-paste'),
                onPressed: _submitting ? null : _pasteClipboard,
                icon: Icon(
                  LucideIcons.clipboardPaste,
                  size: 14,
                  color: qy.accent,
                ),
                label: Text(
                  '粘贴剪贴板',
                  style: TextStyle(fontSize: 13, color: qy.accent),
                ),
              ),
            ],
          ),
          TextField(
            key: const ValueKey('mcp-json-input'),
            controller: _controller,
            enabled: !_submitting,
            minLines: 8,
            maxLines: 14,
            autocorrect: false,
            enableSuggestions: false,
            style: monoStyle,
            onChanged: _onChanged,
            decoration: const InputDecoration(hintText: _mcpJsonHint),
          ),
          if (_parseError != null) ...[
            const SizedBox(height: AppSpacing.s),
            QiaoyueFieldError(_parseError!),
          ],
          if (_submitError != null) ...[
            const SizedBox(height: AppSpacing.s),
            QiaoyueStatusBanner(
              icon: LucideIcons.circleAlert,
              title: _submitError!,
              tone: QiaoyuePillTone.warning,
            ),
          ],
          if (assistant != null) ...[
            const SizedBox(height: AppSpacing.m),
            QiaoyueGroupedCard(
              children: [
                QiaoyueSettingsRow(
                  icon: LucideIcons.sparkles,
                  title: '同步启用到「${assistant.name}」',
                  subtitle: '导入后自动绑定到当前助手',
                  showChevron: false,
                  onTap: _submitting
                      ? null
                      : () => setState(
                          () => _bindCurrentAssistant = !_bindCurrentAssistant,
                        ),
                  trailing: AppElasticSwitch(
                    value: _bindCurrentAssistant,
                    onChanged: _submitting
                        ? null
                        : (v) => setState(() => _bindCurrentAssistant = v),
                  ),
                ),
              ],
            ),
          ],
          if (_preview.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.m),
            QiaoyueSectionHeader(title: '解析预览 · ${_preview.length}'),
            const SizedBox(height: AppSpacing.s),
            for (final item in _preview) ...[
              Container(
                margin: const EdgeInsets.only(bottom: AppSpacing.s),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.panelAll,
                  border: Border.all(color: qy.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.profile.name,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                        ),
                        QiaoyueStatusPill(
                          label: item.profile.transport == McpTransport.stdio
                              ? 'stdio'
                              : 'HTTP',
                          tone: QiaoyuePillTone.neutral,
                          showDot: false,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.profile.transport == McpTransport.stdio
                          ? [
                              item.profile.command!.executable,
                              ...item.profile.command!.args,
                            ].join(' ')
                          : redactedMcpEndpoint(item.profile.endpoint),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 12,
                        height: 17,
                        color: qy.ink2,
                        tabular: false,
                      ),
                    ),
                    if (item.inlineBearer != null ||
                        item.inlineHeaders.isNotEmpty ||
                        item.inlineEnvSecrets.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        '将加密保存：${[if (item.inlineBearer != null) 'Bearer', ...item.inlineHeaders.keys, ...item.inlineEnvSecrets.keys].join('、')}',
                        style: TextStyle(fontSize: 12, color: qy.ready),
                      ),
                    ],
                    if (item.needsSecrets) ...[
                      const SizedBox(height: 4),
                      Text(
                        '待补充凭据：${[if (item.missingBearer) 'Bearer', ...item.missingHeaderKeys, ...item.missingEnvSecretKeys].join('、')}',
                        style: TextStyle(fontSize: 12, color: qy.accent),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
