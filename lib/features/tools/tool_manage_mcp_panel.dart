import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import 'mcp_tool_presentation.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';

/// `manage_mcp` 巧月结构化面板：涵盖服务列表、增删改、配置导入、连通诊断与凭据收集。
///
/// 输入：单条 `manage_mcp` [ToolCallRecord]、纯文本回执兜底及可选占位/复制回调。
/// 输出：按操作语义定制的脱敏巧月圆角 `10` 容器；支持在 `test` 失败时直接解析结构化诊断与 stderr。
class ToolManageMcpPanel extends StatelessWidget {
  const ToolManageMcpPanel({
    required this.record,
    this.output = '',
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
    final data = ManageMcpViewData.fromRecord(record);
    final inFlight = ToolPresentation.isInFlight(record.status);

    // 连接测试失败时返回的是结构化诊断 JSON，优先用测试诊断卡展示而非直接落入错误条。
    if (data.action == 'test' && data.test != null) {
      return _McpTestCard(
        recordId: record.id,
        test: data.test!,
        onCopy: onCopy,
      );
    }

    if (record.status == ToolCallStatus.failed) {
      return _McpErrorBanner(
        recordId: record.id,
        message: output.isEmpty ? 'MCP 管理操作失败' : output,
      );
    }

    if (data.action == 'list') {
      if (!data.hasResult && inFlight && runningPlaceholder != null) {
        return runningPlaceholder!;
      }
      return _McpListView(recordId: record.id, servers: data.servers);
    }

    if (data.action == 'test') {
      if (inFlight && runningPlaceholder != null) return runningPlaceholder!;
      return _McpErrorBanner(
        recordId: record.id,
        message: output.isEmpty ? '等待连接测试' : output,
        isError: false,
      );
    }

    if (data.action == 'import_json') {
      return _McpImportView(record: record, data: data, onCopy: onCopy);
    }

    if (data.action == 'request_secrets') {
      return _McpSecretsView(record: record, data: data, onCopy: onCopy);
    }

    if (data.action == 'remove') {
      return _McpRemoveView(record: record, data: data);
    }

    return _McpServerMutationView(record: record, data: data, onCopy: onCopy);
  }
}

class _McpListView extends StatelessWidget {
  const _McpListView({required this.recordId, required this.servers});

  final String recordId;
  final List<McpServerViewItem> servers;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _PanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.plug, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'MCP 服务',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          Text(
            '${servers.length} 个服务',
            style: TextStyle(
              fontSize: 12,
              color: qy.ink2,
              fontFeatures: QiaoyueTypography.tabularFeatures,
            ),
          ),
        ],
      ),
      children: [
        if (servers.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '暂无已配置的 MCP 服务',
              key: ValueKey('tool-result-$recordId'),
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          )
        else
          ToolPanelScrollBox.builder(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            fixedHeight: servers.length > 14,
            builder: (context, controller, physics) => ListView.separated(
              key: ValueKey('tool-result-$recordId'),
              controller: controller,
              shrinkWrap: servers.length <= 14,
              primary: false,
              physics: physics,
              itemCount: servers.length,
              separatorBuilder: (_, _) =>
                  const QiaoyueDashedDivider(indent: 12, endIndent: 12),
              itemBuilder: (_, i) => _McpServerListRow(server: servers[i]),
            ),
          ),
      ],
    );
  }
}

class _McpServerListRow extends StatelessWidget {
  const _McpServerListRow({required this.server});

  final McpServerViewItem server;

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
              _TagBadge(label: server.transportLabel),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  server.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              QiaoyueStatusPill(
                label: server.statusLabel,
                tone: server.enabled && server.boundToAssistant != false
                    ? QiaoyuePillTone.ready
                    : QiaoyuePillTone.neutral,
              ),
            ],
          ),
          if (server.endpointOrCommand.isNotEmpty || server.toolCount > 0) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                if (server.endpointOrCommand.isNotEmpty)
                  Expanded(
                    child: Text(
                      server.endpointOrCommand,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 11.5,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                  )
                else
                  const Spacer(),
                const SizedBox(width: 8),
                Text(
                  '${server.toolCount} 个工具',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: qy.ink2,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _McpServerMutationView extends StatelessWidget {
  const _McpServerMutationView({
    required this.record,
    required this.data,
    this.onCopy,
  });

  final ToolCallRecord record;
  final ManageMcpViewData data;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final server = data.server;
    final name = server?.name ?? 'MCP 服务';
    final pending = ToolPresentation.isInFlight(record.status);
    final secretKeys = server != null && server.configuredSecrets.isNotEmpty
        ? server.configuredSecrets
        : (server?.secretKeys.isNotEmpty == true
              ? server!.secretKeys
              : data.requestedSecretKeys);

    return _PanelFrame(
      header: Row(
        children: [
          _InkBadge(label: data.badgeLabel),
          if (server != null && data.action != 'set_enabled') ...[
            const SizedBox(width: 6),
            _TagBadge(label: server.transportLabel),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 8),
          QiaoyueStatusPill(
            label: pending
                ? (record.status == ToolCallStatus.awaitingConfirmation
                      ? '待确认'
                      : '处理中')
                : (server?.statusLabel ?? '已完成'),
            tone: pending
                ? QiaoyuePillTone.progress
                : (server != null &&
                          server.enabled &&
                          server.boundToAssistant != false
                      ? QiaoyuePillTone.ready
                      : QiaoyuePillTone.neutral),
          ),
        ],
      ),
      children: [
        if (server != null && server.endpointOrCommand.isNotEmpty) ...[
          const QiaoyueDashedDivider(),
          _McpMetaRow(
            label: server.isStdio ? '启动命令' : '服务地址',
            value: server.endpointOrCommand,
            mono: true,
          ),
        ],
        if (server?.cwd != null) ...[
          const QiaoyueDashedDivider(),
          _McpMetaRow(label: '工作目录', value: server!.cwd!, mono: true),
        ],
        if (data.action == 'set_enabled' && !data.hasResult) ...[
          if (data.desiredEnabled != null) ...[
            const QiaoyueDashedDivider(),
            _McpMetaRow(
              label: '全局状态',
              value: data.desiredEnabled! ? '设为启用' : '设为停用',
            ),
          ],
          if (data.desiredBind != null) ...[
            const QiaoyueDashedDivider(),
            _McpMetaRow(
              label: '当前助手',
              value: data.desiredBind! ? '绑定到当前助手' : '从当前助手解绑',
            ),
          ],
        ],
        if (server != null && server.plainEnvKeys.isNotEmpty) ...[
          const QiaoyueDashedDivider(),
          _KeyChipsSection(
            label: '环境变量',
            icon: LucideIcons.slidersHorizontal,
            keys: server.plainEnvKeys,
          ),
        ],
        if (secretKeys.isNotEmpty) ...[
          const QiaoyueDashedDivider(),
          _KeyChipsSection(
            label: server != null && server.configuredSecrets.isNotEmpty
                ? '已保存安全凭据'
                : '安全凭据项',
            icon: LucideIcons.keyRound,
            keys: secretKeys,
          ),
        ],
        if (server != null && server.clearedSecretKeys.isNotEmpty) ...[
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              '地址或命令已变更，已自动清除旧凭据：${server.clearedSecretKeys.join('、')}',
              style: TextStyle(fontSize: 12, color: qy.err),
            ),
          ),
        ],
        if (server?.secretsCancelled == true) ...[
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              '已跳过凭据填写，稍后可在「设置 → MCP 服务」中补填',
              style: TextStyle(fontSize: 12, color: qy.ink2),
            ),
          ),
        ],
        if (data.test != null) ...[
          const QiaoyueDashedDivider(),
          _McpTestDetails(
            recordId: record.id,
            test: data.test!,
            showHeaderRow: true,
            onCopy: onCopy,
          ),
        ],
      ],
    );
  }
}

class _McpTestCard extends StatelessWidget {
  const _McpTestCard({required this.recordId, required this.test, this.onCopy});

  final String recordId;
  final McpTestViewData test;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _PanelFrame(
      header: Row(
        children: [
          const _InkBadge(label: 'MCP'),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: test.serverName,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  if (test.protocolVersion != null)
                    TextSpan(
                      text: '  ${test.protocolVersion}',
                      style: QiaoyueTypography.mono(
                        fontSize: 11,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          QiaoyueStatusPill(
            label: test.ok ? '连接正常' : '连接失败',
            tone: test.ok ? QiaoyuePillTone.ready : QiaoyuePillTone.warning,
          ),
        ],
      ),
      children: [
        const QiaoyueDashedDivider(),
        _McpTestDetails(
          recordId: recordId,
          test: test,
          showHeaderRow: false,
          onCopy: onCopy,
        ),
      ],
    );
  }
}

class _McpTestDetails extends StatelessWidget {
  const _McpTestDetails({
    required this.recordId,
    required this.test,
    required this.showHeaderRow,
    this.onCopy,
  });

  final String recordId;
  final McpTestViewData test;
  final bool showHeaderRow;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (test.ok) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (showHeaderRow) ...[
                  const QiaoyueStatusPill(
                    label: '连接正常',
                    tone: QiaoyuePillTone.ready,
                  ),
                  const SizedBox(width: 8),
                ],
                Text(
                  '发现 ${test.toolCount} 个工具',
                  key: ValueKey('tool-result-$recordId'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: qy.ink2,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
              ],
            ),
            if (test.tools.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tool in test.tools.take(16)) _MonoTag(label: tool),
                  if (test.toolCount > 16)
                    _MonoTag(label: '等 ${test.toolCount} 个', muted: true),
                ],
              ),
            ],
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(LucideIcons.circleAlert, size: 14, color: qy.err),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  test.errorMessage ?? '连接测试失败',
                  key: ValueKey('tool-result-$recordId'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    color: qy.err,
                  ),
                ),
              ),
            ],
          ),
          if (test.needsAuth || test.needsUbuntu) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (test.needsAuth)
                  const QiaoyueStatusPill(
                    label: '需要配置凭据',
                    tone: QiaoyuePillTone.warning,
                  ),
                if (test.needsUbuntu)
                  const QiaoyueStatusPill(
                    label: '需先准备 Ubuntu 环境',
                    tone: QiaoyuePillTone.warning,
                  ),
              ],
            ),
          ],
          if (test.stderrTail != null && test.stderrTail!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.tagAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: onCopy != null
                        ? const EdgeInsets.fromLTRB(10, 2, 2, 2)
                        : const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                    child: Row(
                      children: [
                        Text(
                          '诊断日志 stderr',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: qy.ink2,
                          ),
                        ),
                        const Spacer(),
                        if (onCopy != null)
                          IconButton(
                            tooltip: '复制诊断日志',
                            onPressed: () =>
                                onCopy!(test.stderrTail!, '复制诊断日志'),
                            icon: Icon(
                              LucideIcons.copy,
                              size: 13,
                              color: qy.ink2,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const QiaoyueDashedDivider(),
                  ToolPanelScrollBox(
                    defaultMaxHeight: 120,
                    previewMaxHeight: 96,
                    pinnedMaxHeight: 240,
                    padding: const EdgeInsets.all(10),
                    child: SelectionArea(
                      child: Text(
                        test.stderrTail!,
                        style: QiaoyueTypography.mono(
                          fontSize: 11.5,
                          height: 16,
                          color: qy.ink3,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _McpImportView extends StatelessWidget {
  const _McpImportView({required this.record, required this.data, this.onCopy});

  final ToolCallRecord record;
  final ManageMcpViewData data;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return _PanelFrame(
      header: Row(
        children: [
          const _InkBadge(label: '导入配置'),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'MCP 服务',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          if (data.servers.isNotEmpty)
            Text(
              '${data.servers.length} 个服务',
              style: TextStyle(
                fontSize: 12,
                color: qy.ink2,
                fontFeatures: QiaoyueTypography.tabularFeatures,
              ),
            ),
        ],
      ),
      children: [
        if (data.servers.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              data.importJsonError ?? '未识别到 MCP 服务条目',
              key: ValueKey('tool-result-${record.id}'),
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          )
        else
          ToolPanelScrollBox(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, item) in data.servers.indexed) ...[
                  if (i > 0)
                    const QiaoyueDashedDivider(indent: 12, endIndent: 12),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            _TagBadge(label: item.transportLabel),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (item.test != null)
                              QiaoyueStatusPill(
                                label: item.test!.ok
                                    ? '${item.test!.toolCount} 个工具'
                                    : '连接失败',
                                tone: item.test!.ok
                                    ? QiaoyuePillTone.ready
                                    : QiaoyuePillTone.warning,
                              )
                            else if (item.secretsCancelled)
                              const QiaoyueStatusPill(
                                label: '待填凭据',
                                tone: QiaoyuePillTone.neutral,
                              ),
                          ],
                        ),
                        if (item.endpointOrCommand.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            item.endpointOrCommand,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: QiaoyueTypography.mono(
                              fontSize: 11.5,
                              height: 16,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                        if (item.configuredSecrets.isNotEmpty ||
                            item.secretKeys.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final key
                                  in item.configuredSecrets.isNotEmpty
                                      ? item.configuredSecrets
                                      : item.secretKeys)
                                _KeyChip(
                                  icon: LucideIcons.keyRound,
                                  label: key,
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _McpSecretsView extends StatelessWidget {
  const _McpSecretsView({
    required this.record,
    required this.data,
    this.onCopy,
  });

  final ToolCallRecord record;
  final ManageMcpViewData data;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final pending = ToolPresentation.isInFlight(record.status);
    final keys = data.configuredSecrets.isNotEmpty
        ? data.configuredSecrets
        : data.requestedSecretKeys;
    final pill = pending
        ? const QiaoyueStatusPill(label: '等待输入', tone: QiaoyuePillTone.progress)
        : data.secretsSubmitted == false
        ? const QiaoyueStatusPill(label: '已取消', tone: QiaoyuePillTone.neutral)
        : const QiaoyueStatusPill(label: '已安全保存', tone: QiaoyuePillTone.ready);

    return _PanelFrame(
      header: Row(
        children: [
          Icon(LucideIcons.shieldCheck, size: 14, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.removedName ?? 'MCP 服务',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          const SizedBox(width: 8),
          pill,
        ],
      ),
      children: [
        if (data.secretPrompt != null) ...[
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              data.secretPrompt!,
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: qy.ink3,
              ),
            ),
          ),
        ],
        if (keys.isNotEmpty) ...[
          const QiaoyueDashedDivider(),
          _KeyChipsSection(
            label: data.secretsSubmitted == true ? '已保存凭据项' : '需填写凭据项',
            icon: LucideIcons.keyRound,
            keys: keys,
          ),
        ] else if (data.secretsSubmitted == false) ...[
          const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Text(
              data.secretsMessage ?? '用户取消了凭据输入',
              key: ValueKey('tool-result-${record.id}'),
              style: TextStyle(fontSize: 12.5, color: qy.ink2),
            ),
          ),
        ],
        if (data.test != null) ...[
          const QiaoyueDashedDivider(),
          _McpTestDetails(
            recordId: record.id,
            test: data.test!,
            showHeaderRow: true,
            onCopy: onCopy,
          ),
        ],
      ],
    );
  }
}

class _McpRemoveView extends StatelessWidget {
  const _McpRemoveView({required this.record, required this.data});

  final ToolCallRecord record;
  final ManageMcpViewData data;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final pending = ToolPresentation.isInFlight(record.status);
    return _PanelFrame(
      header: Row(
        children: [
          const _InkBadge(label: '移除', danger: true),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              data.removedName ?? 'MCP 服务',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: qy.ink,
              ),
            ),
          ),
          QiaoyueStatusPill(
            label: pending ? '待确认' : '已移除',
            tone: pending ? QiaoyuePillTone.warning : QiaoyuePillTone.neutral,
          ),
        ],
      ),
      children: [
        const QiaoyueDashedDivider(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Text(
            pending ? '将移除 MCP 服务配置、关联凭据并解绑助手' : '已移除 MCP 服务配置、关联凭据并解绑助手',
            key: ValueKey('tool-result-${record.id}'),
            style: TextStyle(fontSize: 12.5, color: qy.ink2),
          ),
        ),
      ],
    );
  }
}

class _PanelFrame extends StatelessWidget {
  const _PanelFrame({required this.header, required this.children});

  final Widget header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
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
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: header,
          ),
          ...children,
        ],
      ),
    );
  }
}

class _InkBadge extends StatelessWidget {
  const _InkBadge({required this.label, this.danger = false});

  final String label;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: danger ? qy.errBg : qy.inkBtn,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          height: 14 / 10.5,
          fontWeight: FontWeight.w600,
          color: danger ? qy.err : qy.onInkBtn,
        ),
      ),
    );
  }
}

class _TagBadge extends StatelessWidget {
  const _TagBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: qy.tag,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: QiaoyueTypography.mono(
          fontSize: 10.5,
          height: 14,
          fontWeight: FontWeight.w600,
          color: qy.ink3,
        ),
      ),
    );
  }
}

class _MonoTag extends StatelessWidget {
  const _MonoTag({required this.label, this.muted = false});

  final String label;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: muted ? qy.track : qy.tag,
        borderRadius: AppRadius.tagAll,
      ),
      child: Text(
        label,
        style: QiaoyueTypography.mono(
          fontSize: 11,
          height: 15,
          color: muted ? qy.ink2 : qy.ink3,
        ),
      ),
    );
  }
}

class _KeyChipsSection extends StatelessWidget {
  const _KeyChipsSection({
    required this.label,
    required this.icon,
    required this.keys,
  });

  final String label;
  final IconData icon;
  final List<String> keys;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: qy.ink2,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final key in keys) _KeyChip(icon: icon, label: key),
            ],
          ),
        ],
      ),
    );
  }
}

class _KeyChip extends StatelessWidget {
  const _KeyChip({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: qy.tag, borderRadius: AppRadius.tagAll),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: qy.ink2),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 15,
                color: qy.ink3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _McpMetaRow extends StatelessWidget {
  const _McpMetaRow({
    required this.label,
    required this.value,
    this.mono = false,
  });

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: qy.ink2)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: mono
                  ? QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink,
                    )
                  : TextStyle(fontSize: 12.5, color: qy.ink),
            ),
          ),
        ],
      ),
    );
  }
}

class _McpErrorBanner extends StatelessWidget {
  const _McpErrorBanner({
    required this.recordId,
    required this.message,
    this.isError = true,
  });

  final String recordId;
  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: isError ? qy.errBg : qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: isError ? qy.errBorder : qy.line),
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
            if (isError) ...[
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(LucideIcons.circleAlert, size: 15, color: qy.err),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: SelectionArea(
                child: Text(
                  message,
                  key: ValueKey('tool-result-$recordId'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 19 / 12.5,
                    color: isError ? qy.err : qy.ink2,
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
