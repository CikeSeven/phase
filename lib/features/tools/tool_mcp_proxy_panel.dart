import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../chat/chat_code_highlighter.dart';
import 'mcp_tool_presentation.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';
import '../../core/widgets/icons/icons.dart';

/// `mcp_search` 巧月检索面板：茜晕检索词胶囊 + 命中统计 + 虚线分隔工具清单（不倾倒 inputSchema JSON）。
///
/// 输入：单条 `mcp_search` [ToolCallRecord]、兜底纯文本输出与可选运行占位。
/// 输出：与 `ToolSearchPanel` 一致的巧月搜索视图；副作用：无。
class ToolMcpSearchPanel extends StatelessWidget {
  const ToolMcpSearchPanel({
    required this.record,
    required this.output,
    this.runningPlaceholder,
    super.key,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isUnified = record.toolName == 'tool_search';
    if (record.status == ToolCallStatus.failed) {
      return _ProxyErrorBanner(
        recordId: record.id,
        message: output.isEmpty
            ? (isUnified ? '发现工具失败' : '搜索 MCP 工具失败')
            : output,
      );
    }
    final data = McpSearchViewData.fromRecord(record);
    final awaitingConfirm =
        record.status == ToolCallStatus.awaitingConfirmation;
    if (!data.hasResult &&
        !awaitingConfirm &&
        ToolPresentation.isInFlight(record.status) &&
        runningPlaceholder != null) {
      return runningPlaceholder!;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (data.categoryLabel != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.tag,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Text(
                  '范围：${data.categoryLabel!}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink3,
                  ),
                ),
              ),
            if (data.exactTool != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.halo,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Text(
                  data.exactTool!,
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 16,
                    fontWeight: FontWeight.w600,
                    color: qy.accent,
                  ),
                ),
              ),
            if (data.query != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.halo,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Text(
                  data.query!,
                  style: QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 16,
                    fontWeight: FontWeight.w600,
                    color: qy.accent,
                  ),
                ),
              ),
            if (data.serverFilter != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.tag,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Text(
                  '服务：${data.serverFilter!}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink3,
                  ),
                ),
              ),
            if (data.propertyPath != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: qy.tag,
                  borderRadius: AppRadius.tagAll,
                ),
                child: Text(
                  '属性：${data.propertyPath!}',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink3,
                  ),
                ),
              ),
            if (awaitingConfirm && !data.hasResult)
              Text(
                '待确认后按条件检索当前已授权工具目录',
                style: TextStyle(fontSize: 12, color: qy.ink2),
              )
            else
              Text(
                data.totalMatches == 0
                    ? '无匹配工具'
                    : data.hasMore
                    ? '命中 ${data.totalMatches} 个工具（已展示本页，还有更多）'
                    : '命中 ${data.totalMatches} 个工具',
                style: TextStyle(
                  fontSize: 12,
                  color: qy.ink2,
                  fontFeatures: QiaoyueTypography.tabularFeatures,
                ),
              ),
          ],
        ),
        if (data.activatedBuiltInTools.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '已激活原生调用：',
                style: TextStyle(fontSize: 11.5, color: qy.ink2),
              ),
              for (final toolName in data.activatedBuiltInTools)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.halo,
                    borderRadius: AppRadius.tagAll,
                  ),
                  child: Text(
                    ToolPresentation.toolLabel(toolName),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: qy.accent,
                    ),
                  ),
                ),
            ],
          ),
        ],
        if (!awaitingConfirm || data.hasResult) ...[
          const SizedBox(height: 8),
          if (data.tools.isEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isUnified ? '未找到匹配的可用工具' : '未找到匹配的 MCP 工具',
                    key: ValueKey('tool-result-${record.id}'),
                    style: TextStyle(fontSize: 12.5, color: qy.ink2),
                  ),
                  if (data.servers.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      '已启用服务：${data.servers.map((s) => '${s.name}（${s.toolCount}）').join('、')}',
                      style: TextStyle(fontSize: 12, color: qy.ink2),
                    ),
                  ],
                ],
              ),
            )
          else
            Container(
              decoration: BoxDecoration(
                color: qy.surface,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: ToolPanelScrollBox.builder(
                defaultMaxHeight: 240,
                previewMaxHeight: 108,
                pinnedMaxHeight: 420,
                fixedHeight: data.tools.length > 14,
                builder: (context, controller, physics) => ListView.separated(
                  key: ValueKey('tool-result-${record.id}'),
                  controller: controller,
                  shrinkWrap: data.tools.length <= 14,
                  primary: false,
                  physics: physics,
                  itemCount: data.tools.length,
                  separatorBuilder: (_, _) =>
                      const QiaoyueDashedDivider(indent: 12, endIndent: 12),
                  itemBuilder: (_, i) => _McpSearchToolRow(item: data.tools[i]),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

class _McpSearchToolRow extends StatelessWidget {
  const _McpSearchToolRow({required this.item});

  final McpSearchToolViewItem item;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 112),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.tag,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    item.serverName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 14 / 11,
                      fontWeight: FontWeight.w600,
                      color: qy.ink3,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.isBuiltIn
                      ? '${ToolPresentation.toolLabel(item.toolName)} (${item.toolName})'
                      : item.toolName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: QiaoyueTypography.mono(
                    fontSize: 12.5,
                    height: 17,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              if (item.activationLabel != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: item.activationLabel == '已激活' ? qy.halo : qy.tag,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    item.activationLabel!,
                    style: TextStyle(
                      fontSize: 10.5,
                      height: 14 / 10.5,
                      fontWeight: FontWeight.w600,
                      color: item.activationLabel == '已激活'
                          ? qy.accent
                          : qy.ink3,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (item.description.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              item.description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ],
          if (item.params.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '参数：${item.params.join(', ')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 15,
                color: qy.ink2,
              ),
            ),
          ],
          if (item.schemaTag != null) ...[
            const SizedBox(height: 4),
            Text(
              item.schemaTag!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, height: 15 / 11, color: qy.ink2),
            ),
          ],
        ],
      ),
    );
  }
}

/// `mcp_call` 巧月代理调用面板：对齐直连 `mcp:*` 规格，拆封外层 `server`/`tool`/`arguments` 包装。
///
/// 输入：单条 `mcp_call` [ToolCallRecord]、呈现文本输出及可选占位/复制回调。
/// 输出：`MCP` 墨底标牌 + 服务名 + 工具名 + 虚线业务参数表 + 着色/纯文本输出区。
class ToolMcpCallPanel extends StatelessWidget {
  const ToolMcpCallPanel({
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

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final data = McpCallViewData.fromRecord(record, output);
    final failed = record.status == ToolCallStatus.failed;
    final running =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared;
    final hasOutput = data.output.isNotEmpty;
    final showCopy = hasOutput && onCopy != null;

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: qy.code,
            padding: showCopy
                ? const EdgeInsets.fromLTRB(10, 0, 2, 0)
                : const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: qy.inkBtn,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'MCP',
                    style: QiaoyueTypography.mono(
                      fontSize: 10.5,
                      height: 14,
                      fontWeight: FontWeight.w600,
                      color: qy.onInkBtn,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  data.serverName,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    data.toolName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 17,
                      color: qy.ink2,
                    ),
                  ),
                ),
                if (showCopy)
                  IconButton(
                    tooltip: '复制输出',
                    onPressed: () => onCopy!(data.output, '复制输出'),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 14,
                      color: qy.ink2,
                    ),
                  ),
              ],
            ),
          ),
          if (data.arguments.isNotEmpty)
            ToolPanelScrollBox(
              defaultMaxHeight: 160,
              previewMaxHeight: hasOutput || failed ? 72 : 108,
              pinnedMaxHeight: 240,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, entry) in data.arguments.entries.indexed) ...[
                    if (i > 0) const QiaoyueDashedDivider(),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 84,
                            child: Text(
                              entry.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: QiaoyueTypography.mono(
                                fontSize: 11.5,
                                height: 17,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              entry.value is String
                                  ? entry.value as String
                                  : const JsonEncoder().convert(entry.value),
                              style: QiaoyueTypography.mono(
                                fontSize: 12,
                                height: 17,
                                color: qy.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          if (failed) ...[
            const QiaoyueDashedDivider(),
            Container(
              color: qy.errBg,
              child: ToolPanelScrollBox(
                defaultMaxHeight: 180,
                previewMaxHeight: 108,
                pinnedMaxHeight: 320,
                padding: const EdgeInsets.all(10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: QiaoyueIcon(
                        QiaoyueIcons.error,
                        size: 14,
                        color: qy.err,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: SelectionArea(
                        child: Text(
                          hasOutput ? data.output : 'MCP 工具调用失败',
                          key: ValueKey('tool-result-${record.id}'),
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 18 / 12.5,
                            color: qy.err,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ] else if (hasOutput) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 220,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              scrollKey: PageStorageKey('tool-output-${record.id}'),
              padding: const EdgeInsets.all(10),
              child: SelectionArea(
                child: _buildResultBody(context, data.output),
              ),
            ),
          ] else if (running && runningPlaceholder != null) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.all(12),
              child: runningPlaceholder!,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResultBody(BuildContext context, String text) {
    final qy = context.qy;
    final trimmed = text.trimLeft();
    final looksStructured =
        trimmed.startsWith('{') ||
        trimmed.startsWith('[') ||
        trimmed.startsWith('<');
    if (looksStructured) {
      final style = QiaoyueTypography.mono(
        fontSize: 12,
        height: 18,
        color: qy.ink3,
      );
      return HighlightedCodeText(
        text,
        key: ValueKey('tool-result-${record.id}'),
        style: style,
        highlightSpan: ChatCodeHighlighter.highlight(
          context,
          language: null,
          code: text,
          style: style,
        ),
      );
    }
    return Text(
      text,
      key: ValueKey('tool-result-${record.id}'),
      style: TextStyle(fontSize: 12.5, height: 19 / 12.5, color: qy.ink3),
    );
  }
}

class _ProxyErrorBanner extends StatelessWidget {
  const _ProxyErrorBanner({required this.recordId, required this.message});

  final String recordId;
  final String message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: QiaoyueIcon(QiaoyueIcons.error, size: 15, color: qy.err),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SelectionArea(
                child: Text(
                  message,
                  key: ValueKey('tool-result-$recordId'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 19 / 12.5,
                    color: qy.err,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
