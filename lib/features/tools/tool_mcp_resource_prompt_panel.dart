import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import 'tool_builtin_panels.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';

/// `mcp_resource` 与 `mcp_prompt` 巧月结构化工具面板。
///
/// 完整覆盖收起摘要外的所有展开状态：待确认预览、运行占位、列表/读取/获取结果与失败诊断，
/// 严禁倾倒原始 JSON 协议包装键。
class ToolMcpResourcePromptPanel extends StatelessWidget {
  const ToolMcpResourcePromptPanel({
    required this.record,
    required this.output,
    this.runningPlaceholder,
    this.onCopy,
    super.key,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;

  bool get _isResource => record.toolName == 'mcp_resource';

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (record.status == ToolCallStatus.failed) {
      final errorMessage = output.trim().isNotEmpty
          ? output.trim()
          : (record.result?.trim() ?? '');
      return Container(
        decoration: BoxDecoration(
          color: qy.errBg,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.errBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: ToolPanelScrollBox(
          defaultMaxHeight: 200,
          previewMaxHeight: 108,
          pinnedMaxHeight: 320,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  errorMessage.isEmpty
                      ? (_isResource ? 'MCP 资源操作失败' : 'MCP 提示词操作失败')
                      : errorMessage,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    color: qy.err,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final decoded = _tryDecodeMap(record.result) ?? _tryDecodeMap(output);
    if (decoded == null &&
        record.status != ToolCallStatus.awaitingConfirmation &&
        ToolPresentation.isInFlight(record.status) &&
        runningPlaceholder != null) {
      return runningPlaceholder!;
    }

    if (decoded == null) {
      return _buildPreview(context);
    }

    return _isResource
        ? _buildResourceResult(context, decoded)
        : _buildPromptResult(context, decoded);
  }

  Widget _buildPreview(BuildContext context) {
    final qy = context.qy;
    final args = record.arguments;
    final action = args['action'] as String? ?? 'list';
    final server = args['server'] as String?;
    final rawTarget = _isResource
        ? args['uri'] as String?
        : args['name'] as String?;
    final target = _isResource && rawTarget != null
        ? _sanitizeMcpUri(rawTarget)
        : rawTarget;
    final actionTitle = _isResource
        ? (action == 'read' ? '读取资源' : '列出资源')
        : (action == 'get' ? '获取提示词' : '列出提示词');

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HeaderBar(badge: 'MCP', title: actionTitle, subtitle: server),
          if (target != null && target.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Text(
                target,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 18,
                  color: qy.ink,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResourceResult(
    BuildContext context,
    Map<String, dynamic> decoded,
  ) {
    final qy = context.qy;
    final action =
        decoded['action'] as String? ??
        (record.arguments['action'] as String? ?? 'list');
    final server =
        decoded['server'] as String? ?? record.arguments['server'] as String?;

    if (action == 'list') {
      final resources = (decoded['resources'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      final templates = (decoded['templates'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      final total = resources.length + templates.length;

      return Container(
        decoration: BoxDecoration(
          color: qy.surface,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _HeaderBar(
              badge: 'MCP 资源',
              title: total == 0 ? '暂无可用资源' : '共 $total 项资源与模板',
              subtitle: server,
            ),
            if (total > 0) ...[
              const QiaoyueDashedDivider(),
              ToolPanelScrollBox.builder(
                defaultMaxHeight: 220,
                previewMaxHeight: 108,
                pinnedMaxHeight: 420,
                fixedHeight: total > 14,
                builder: (context, controller, physics) => ListView(
                  controller: controller,
                  primary: false,
                  shrinkWrap: total <= 14,
                  physics: physics,
                  padding: EdgeInsets.zero,
                  children: [
                    for (var i = 0; i < resources.length; i++) ...[
                      if (i > 0) const QiaoyueDashedDivider(),
                      _ResourceRow(
                        server: resources[i]['server'] as String?,
                        name: resources[i]['name'] as String? ?? '',
                        uri: resources[i]['uri'] as String? ?? '',
                        mimeType: resources[i]['mimeType'] as String?,
                        description: resources[i]['description'] as String?,
                      ),
                    ],
                    for (var i = 0; i < templates.length; i++) ...[
                      if (resources.isNotEmpty || i > 0)
                        const QiaoyueDashedDivider(),
                      _ResourceRow(
                        server: templates[i]['server'] as String?,
                        name: templates[i]['name'] as String? ?? '',
                        uri: templates[i]['uriTemplate'] as String? ?? '',
                        mimeType: templates[i]['mimeType'] as String?,
                        description: templates[i]['description'] as String?,
                        isTemplate: true,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    }

    final uri = _sanitizeMcpUri(
      decoded['uri'] as String? ?? (record.arguments['uri'] as String? ?? ''),
    );
    final contents = (decoded['contents'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final combinedText = [
      for (final item in contents)
        if (item['text'] is String)
          item['text'] as String
        else if (item['binaryBytes'] is num)
          '二进制资源（${item['mimeType'] ?? 'application/octet-stream'}，${item['binaryBytes']} B）',
    ].join('\n\n');

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HeaderBar(
            badge: '资源',
            title: uri.isEmpty ? '已读取资源' : uri,
            subtitle: server,
            onCopy: onCopy != null && combinedText.isNotEmpty
                ? () => onCopy!(combinedText, '已复制资源内容')
                : null,
          ),
          const QiaoyueDashedDivider(),
          ToolPanelScrollBox(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            padding: const EdgeInsets.all(10),
            child: SelectionArea(
              child: Text(
                combinedText.isEmpty ? '（资源内容为空）' : combinedText,
                style: QiaoyueTypography.mono(
                  fontSize: 12,
                  height: 18,
                  color: qy.ink,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPromptResult(
    BuildContext context,
    Map<String, dynamic> decoded,
  ) {
    final qy = context.qy;
    final action =
        decoded['action'] as String? ??
        (record.arguments['action'] as String? ?? 'list');
    final server =
        decoded['server'] as String? ?? record.arguments['server'] as String?;

    if (action == 'list') {
      final prompts = (decoded['prompts'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .toList();
      return Container(
        decoration: BoxDecoration(
          color: qy.surface,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _HeaderBar(
              badge: 'MCP 提示词',
              title: prompts.isEmpty ? '暂无可用提示词' : '共 ${prompts.length} 个提示词模板',
              subtitle: server,
            ),
            if (prompts.isNotEmpty) ...[
              const QiaoyueDashedDivider(),
              ToolPanelScrollBox.builder(
                defaultMaxHeight: 220,
                previewMaxHeight: 108,
                pinnedMaxHeight: 420,
                fixedHeight: prompts.length > 14,
                builder: (context, controller, physics) => ListView.separated(
                  controller: controller,
                  primary: false,
                  shrinkWrap: prompts.length <= 14,
                  physics: physics,
                  padding: EdgeInsets.zero,
                  itemCount: prompts.length,
                  separatorBuilder: (_, _) => const QiaoyueDashedDivider(),
                  itemBuilder: (context, index) {
                    final item = prompts[index];
                    final name = item['name'] as String? ?? '';
                    final desc = item['description'] as String?;
                    final itemServer = item['server'] as String?;
                    final argList = (item['arguments'] as List? ?? const [])
                        .whereType<Map<String, dynamic>>()
                        .map((a) {
                          final argName = a['name'] as String? ?? '';
                          return a['required'] == true ? '$argName*' : argName;
                        })
                        .where((s) => s.isNotEmpty)
                        .toList();
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (itemServer != null && itemServer.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: qy.tag,
                                    borderRadius: AppRadius.tagAll,
                                  ),
                                  child: Text(
                                    itemServer,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: qy.ink3,
                                    ),
                                  ),
                                ),
                              Text(
                                name,
                                style: QiaoyueTypography.mono(
                                  fontSize: 12.5,
                                  height: 17,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink,
                                ),
                              ),
                              if (argList.isNotEmpty)
                                Text(
                                  '(${argList.join(', ')})',
                                  style: QiaoyueTypography.mono(
                                    fontSize: 11.5,
                                    height: 16,
                                    color: qy.ink2,
                                  ),
                                ),
                            ],
                          ),
                          if (desc != null && desc.trim().isNotEmpty) ...[
                            const SizedBox(height: 3),
                            Text(
                              desc.trim(),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 17 / 12,
                                color: qy.ink2,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      );
    }

    final promptName =
        decoded['name'] as String? ??
        (record.arguments['name'] as String? ?? '');
    final messages = (decoded['messages'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final renderedText = [
      for (final msg in messages)
        if (msg['text'] is String && (msg['text'] as String).trim().isNotEmpty)
          '${msg['role'] == 'user' ? '' : '[${msg['role']}] '}${(msg['text'] as String).trim()}',
    ].join('\n\n');

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HeaderBar(
            badge: '提示词',
            title: promptName.isEmpty ? '已获取提示词' : promptName,
            subtitle: server,
            onCopy: onCopy != null && renderedText.isNotEmpty
                ? () => onCopy!(renderedText, '已复制提示词正文')
                : null,
          ),
          const QiaoyueDashedDivider(),
          ToolPanelScrollBox(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            padding: const EdgeInsets.all(10),
            child: SelectionArea(
              child: Text(
                renderedText.isEmpty ? '（提示词无返回正文）' : renderedText,
                style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HeaderBar extends StatelessWidget {
  const _HeaderBar({
    required this.badge,
    required this.title,
    this.subtitle,
    this.onCopy,
  });

  final String badge;
  final String title;
  final String? subtitle;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      color: qy.code,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: qy.inkBtn,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              badge,
              style: QiaoyueTypography.mono(
                fontSize: 10.5,
                height: 14,
                fontWeight: FontWeight.w600,
                color: qy.onInkBtn,
              ),
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
          ],
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 12,
                height: 16,
                color: qy.ink2,
              ),
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: '复制',
              onPressed: onCopy,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              icon: Icon(LucideIcons.copy, size: 14, color: qy.ink2),
            ),
        ],
      ),
    );
  }
}

class _ResourceRow extends StatelessWidget {
  const _ResourceRow({
    required this.server,
    required this.name,
    required this.uri,
    this.mimeType,
    this.description,
    this.isTemplate = false,
  });

  final String? server;
  final String name;
  final String uri;
  final String? mimeType;
  final String? description;
  final bool isTemplate;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (server != null && server!.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: qy.tag,
                    borderRadius: AppRadius.tagAll,
                  ),
                  child: Text(
                    server!,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: qy.ink3,
                    ),
                  ),
                ),
              if (isTemplate)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: qy.tag,
                    borderRadius: AppRadius.tagAll,
                  ),
                  child: Text(
                    '模板',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink3,
                    ),
                  ),
                ),
              Text(
                name.isEmpty ? uri : name,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
              if (mimeType != null && mimeType!.isNotEmpty)
                Text(
                  mimeType!,
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    color: qy.ink2,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            _sanitizeMcpUri(uri),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: QiaoyueTypography.mono(
              fontSize: 11.5,
              height: 16,
              color: qy.ink2,
            ),
          ),
          if (description != null && description!.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              description!.trim(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ],
        ],
      ),
    );
  }
}

String _sanitizeMcpUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return sanitizeHttpUrlForDisplay(trimmed);
  }
  return trimmed;
}

Map<String, dynamic>? _tryDecodeMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}
