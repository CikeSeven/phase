import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_permission.dart';
import '../../../data/models/tool_source.dart';
import '../tools/shell_command_highlighter.dart';
import '../tools/tool_browser_panel.dart';
import '../tools/tool_builtin_panels.dart';
import '../tools/tool_call_display.dart';
import '../tools/tool_code_view.dart';
import '../tools/tool_diff.dart';
import '../tools/tool_diff_view.dart';
import '../tools/tool_executor.dart';
import '../tools/tool_manage_mcp_panel.dart';
import '../tools/tool_mcp_proxy_panel.dart';
import '../tools/tool_mcp_resource_prompt_panel.dart';
import '../tools/tool_media_generation_panel.dart';
import '../tools/tool_media_panel.dart';
import '../tools/tool_memory_history_panel.dart';
import '../tools/tool_presentation.dart';
import '../tools/tool_question_panel.dart';
import '../tools/tool_skill_panel.dart';
import '../tools/tool_subagent_panel.dart';
import '../tools/tool_ui_spec_panel.dart';
import 'chat_code_highlighter.dart';
import 'tool_artifact_viewer.dart';
import '../../core/widgets/icons/icons.dart';

/// 确认面板的结果。
enum ToolConfirmationOutcome {
  allowOnce,
  allowApplicationOperationsForRun,
  reject,
  stopTask,
  expired,
}

Future<ToolConfirmationOutcome> showToolConfirmationSheet(
  BuildContext context,
  ToolConfirmationRequest request, {
  bool isChildRun = false,
  String? childTaskTitle,
  String? originUiTitle,
  Map<String, Attachment> attachments = const {},
}) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final outcome = await showAppOptionSheet<ToolConfirmationOutcome>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (context) => ToolConfirmationSheet(
      request: request,
      isChildRun: isChildRun,
      childTaskTitle: childTaskTitle,
      originUiTitle: originUiTitle,
      attachments: attachments,
    ),
  );
  return outcome ?? ToolConfirmationOutcome.expired;
}

/// 巧月工具确认底板（Thread-Confirm）：Serif 18/26 工具名 + 茜晕倒计时胶囊 + 参数预览 + 虚线元数据 + 分段授权范围 + 茜色主确认按钮。
class ToolConfirmationSheet extends StatefulWidget {
  const ToolConfirmationSheet({
    required this.request,
    this.isChildRun = false,
    this.childTaskTitle,
    this.originUiTitle,
    this.attachments = const {},
    super.key,
  });

  final ToolConfirmationRequest request;
  final bool isChildRun;
  final String? childTaskTitle;

  /// 若由生成式 UI 界面内动作触发，展示来源行并锁定为单次授权（规范 07）。
  final String? originUiTitle;
  final Map<String, Attachment> attachments;

  @override
  State<ToolConfirmationSheet> createState() => _ToolConfirmationSheetState();
}

class _ToolConfirmationSheetState extends State<ToolConfirmationSheet> {
  static const _urgent = Duration(seconds: 10);

  Duration? _remaining;
  Timer? _ticker;
  bool _decided = false;
  late PermissionGrantScope _grantScope;

  String? get _effectiveOriginUiTitle {
    final explicit = widget.originUiTitle?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final fromRequest = widget.request.originUiTitle?.trim();
    if (fromRequest != null && fromRequest.isNotEmpty) return fromRequest;
    return null;
  }

  bool get _isFromGeneratedUi => _effectiveOriginUiTitle != null;

  bool get _forceSingleUse =>
      _isFromGeneratedUi || widget.request.forceSingleUse;

  @override
  void initState() {
    super.initState();
    _grantScope = !_forceSingleUse && widget.request.applicationOperationsForRun
        ? PermissionGrantScope.run
        : PermissionGrantScope.once;
    _remaining = _timeLeft();
    if (_remaining case final remaining?) {
      if (remaining <= Duration.zero) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _decide(ToolConfirmationOutcome.expired),
        );
        return;
      }
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Duration? _timeLeft() {
    final expiresAt = widget.request.expiresAt;
    if (expiresAt == null) return null;
    final left = expiresAt.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  void _tick() {
    final left = _timeLeft();
    if (left == null) return;
    if (left <= Duration.zero) {
      _decide(ToolConfirmationOutcome.expired);
      return;
    }
    if (mounted) setState(() => _remaining = left);
  }

  void _decide(ToolConfirmationOutcome outcome) {
    if (_decided) return;
    _decided = true;
    _ticker?.cancel();
    if (mounted) Navigator.of(context).pop(outcome);
  }

  static String? _resolveSubtitle(ToolConfirmationRequest request) {
    final record = request.record;
    if (record.source?.kind == ToolSourceKind.mcp) {
      return 'MCP · ${record.source?.originalName ?? record.target ?? "远程工具"}';
    }
    String? sanitize(String? value) {
      if (value == null) return null;
      if (isMemoryHistoryToolName(record.toolName)) {
        final safe = redactMemoryHistoryText(value);
        return safe.isEmpty ? null : safe;
      }
      return value;
    }

    final description = ToolCallDisplay.description(record);
    if (description != null) return sanitize(description);
    final label = ToolPresentation.recordLabel(record);
    final summary = request.summary.trim();
    if (summary.isEmpty || summary == label) return null;
    if (summary.startsWith('$label ') || summary.startsWith('$label：')) {
      final stripped = summary.substring(label.length + 1).trim();
      return stripped.isNotEmpty ? sanitize(stripped) : null;
    }
    final firstLine = summary.split('\n').first.trim();
    return (firstLine.isNotEmpty && firstLine != label)
        ? sanitize(firstLine)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final record = widget.request.record;
    final subtitle = _resolveSubtitle(widget.request);

    return AppSheet(
      footerMaxHeightFactor: 0.36,
      title: ToolPresentation.recordLabel(record),
      subtitle: subtitle,
      showClose: false,
      scrollableChild: false,
      fitContent: true,
      titleTrailing: _remaining == null
          ? null
          : _CountdownBadge(
              remaining: _remaining!,
              urgent: _remaining! <= _urgent,
            ),
      footer: _ConfirmationFooter(grantScope: _grantScope, onDecide: _decide),
      child: Column(
        key: const ValueKey('tool-confirmation-body'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_isFromGeneratedUi) ...[
            Container(
              key: const ValueKey('tool-confirmation-ui-origin-badge'),
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.innerAll,
                border: Border.all(color: qy.line),
              ),
              child: Row(
                children: [
                  QiaoyueIcon(QiaoyueIcons.widget, size: 14, color: qy.ink2),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '来自「$_effectiveOriginUiTitle」界面 · 仅本次授权',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 17 / 12.5,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (widget.isChildRun) ...[
            Container(
              key: const ValueKey('tool-confirmation-child-badge'),
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: qy.halo,
                borderRadius: AppRadius.innerAll,
              ),
              child: Row(
                children: [
                  QiaoyueIcon(
                    QiaoyueIcons.subagent,
                    size: 14,
                    color: qy.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.childTaskTitle != null &&
                              widget.childTaskTitle!.trim().isNotEmpty
                          ? '子任务请求确认 · ${widget.childTaskTitle!.trim()}'
                          : '子任务请求确认',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 17 / 12.5,
                        fontWeight: FontWeight.w600,
                        color: qy.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (widget.request.permission?.reason case final reason?)
            if (reason.isNotEmpty &&
                reason != '此操作需要本次确认' &&
                reason != '应用操作需要批准本次或本轮范围') ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text(
                  reason,
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.ink2,
                  ),
                ),
              ),
            ],
          _buildToolBody(record),
          if (!_forceSingleUse &&
              widget.request.applicationOperationsForRun) ...[
            const SizedBox(height: 14),
            Text(
              '授权范围',
              style: TextStyle(
                fontSize: 13,
                height: 18 / 13,
                fontWeight: FontWeight.w600,
                color: qy.ink2,
              ),
            ),
            const SizedBox(height: 6),
            QiaoyueSegmentedControl<PermissionGrantScope>(
              value: _grantScope,
              options: const [
                (value: PermissionGrantScope.once, label: '仅本次'),
                (value: PermissionGrantScope.run, label: '本轮均允许'),
              ],
              onChanged: _decided
                  ? null
                  : (scope) => setState(() => _grantScope = scope),
            ),
          ],
          const SizedBox(height: AppSpacing.l),
        ],
      ),
    );
  }

  Widget _buildToolBody(ToolCallRecord record) {
    return switch (record.toolName) {
      'shell' || 'android_shell' || 'root_device' => _ShellCommandCard(
        command: record.arguments['command'] as String? ?? '',
        cwd: record.arguments['cwd'] as String?,
        timeout: record.arguments['timeout'] as num?,
      ),
      'write_file' || 'edit_file' => _FileOperationCard(record: record),
      'generate_image' || 'generate_video' => ToolMediaGenerationPanel(
        record: record,
        attachments: widget.attachments,
        onCopy: (text, label) => _copyText(context, text, label),
        onOpenReferenceGallery: (images, index) => unawaited(
          showToolArtifactGallery(context, images, initialIndex: index),
        ),
      ),
      'video_metadata' || 'video_read' => ToolVideoReadPanel(record: record),
      'http_request' => _HttpRequestCard(record: record),
      'install_packages' => ToolInstallPackagesPanel(
        record: record,
        output: '',
      ),
      'web_search' ||
      r'$web_search' ||
      'web_fetch' => ToolWebPreviewPanel(record: record, output: ''),
      'browser' => ToolBrowserPanel(
        record: record,
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'manage_skill' => ToolManageSkillPanel(
        record: record,
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'manage_mcp' => ToolManageMcpPanel(
        record: record,
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'tool_search' ||
      'mcp_search' => ToolMcpSearchPanel(record: record, output: ''),
      'mcp_call' => ToolMcpCallPanel(
        record: record,
        output: '',
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'mcp_resource' || 'mcp_prompt' => ToolMcpResourcePromptPanel(
        record: record,
        output: '',
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'delegate_task' => ToolSubagentPanel(
        record: record,
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'read_memory' ||
      'write_memory' ||
      'update_memory' ||
      'delete_memory' => ToolMemoryPanel(
        record: record,
        output: '',
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'search_history' || 'read_conversation' => ToolCrossConversationPanel(
        record: record,
        output: '',
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'ask_question' => ToolQuestionPanel(
        record: record,
        readOnlyPreview: true,
        reportVisibility: false,
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      'read_ui_spec' => ToolReadUiSpecPanel(
        record: record,
        output: '',
        onCopy: (text, label) => _copyText(context, text, label),
      ),
      _ => _GenericParameterList(record: record),
    };
  }
}

class _CountdownBadge extends StatelessWidget {
  const _CountdownBadge({required this.remaining, required this.urgent});

  final Duration remaining;
  final bool urgent;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      key: const ValueKey('tool-confirmation-countdown'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: urgent ? qy.errBg : qy.halo,
        borderRadius: AppRadius.controlAll,
      ),
      child: Text(
        '剩余 ${remaining.inSeconds} 秒',
        maxLines: 1,
        style: TextStyle(
          fontSize: 12,
          height: 16 / 12,
          fontWeight: FontWeight.w600,
          color: urgent ? qy.err : qy.accent,
          fontFeatures: QiaoyueTypography.tabularFeatures,
        ),
      ),
    );
  }
}

class _ShellCommandCard extends StatelessWidget {
  const _ShellCommandCard({required this.command, this.cwd, this.timeout});

  final String command;
  final String? cwd;
  final num? timeout;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: qy.term,
            borderRadius: AppRadius.innerAll,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: SelectableText.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: r'$ ',
                              style: QiaoyueTypography.mono(
                                fontSize: 12.5,
                                height: 19,
                                fontWeight: FontWeight.w600,
                                color: qy.termPrompt,
                              ),
                            ),
                            ShellCommandHighlighter.render(
                              context,
                              command,
                              QiaoyueTypography.mono(
                                fontSize: 12.5,
                                height: 19,
                                color: qy.termInk,
                              ),
                            ),
                          ],
                        ),
                        key: const ValueKey('tool-parameter-command'),
                      ),
                    ),
                    IconButton(
                      tooltip: '复制命令',
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      icon: QiaoyueIcon(
                        QiaoyueIcons.copy,
                        size: 15,
                        color: qy.termDim,
                      ),
                      onPressed: () => _copyText(context, command, '复制命令'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if ((cwd != null && cwd!.isNotEmpty) || timeout != null) ...[
          const SizedBox(height: 10),
          if (cwd != null && cwd!.isNotEmpty)
            _MetaRow(
              label: '工作目录',
              value: cwd!,
              valueKey: const ValueKey('tool-parameter-cwd'),
              mono: true,
            ),
          if (cwd != null && cwd!.isNotEmpty && timeout != null)
            const QiaoyueDashedDivider(),
          if (timeout != null)
            _MetaRow(
              label: '超时',
              value: '$timeout 秒',
              valueKey: const ValueKey('tool-parameter-timeout'),
            ),
        ],
      ],
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({
    required this.label,
    required this.value,
    this.valueKey,
    this.mono = false,
  });

  final String label;
  final String value;
  final Key? valueKey;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final largeText = MediaQuery.textScalerOf(context).scale(13) >= 20;
    final labelText = Text(
      label,
      style: TextStyle(fontSize: 13, color: qy.ink2),
    );
    final valueStyle = mono
        ? QiaoyueTypography.mono(fontSize: 12.5, height: 18, color: qy.ink)
        : TextStyle(
            fontSize: 13,
            color: qy.ink,
            fontFeatures: QiaoyueTypography.tabularFeatures,
          );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (largeText && constraints.maxWidth < 320) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                labelText,
                const SizedBox(height: 2),
                Text(value, key: valueKey, style: valueStyle),
              ],
            );
          }
          return Row(
            children: [
              Flexible(child: labelText),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  value,
                  key: valueKey,
                  textAlign: TextAlign.right,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: valueStyle,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FileOperationCard extends StatelessWidget {
  const _FileOperationCard({required this.record});

  final ToolCallRecord record;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final args = record.arguments;
    final path = (args['path'] as String?) ?? (record.target ?? '');
    final content = args['content'] as String?;
    final edits = args['edits'] as List?;

    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            child: Row(
              children: [
                QiaoyueIcon(
                  record.toolName == 'write_file'
                      ? QiaoyueIcons.fileNew
                      : QiaoyueIcons.fileEdit,
                  size: 15,
                  color: qy.ink2,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    path,
                    key: const ValueKey('tool-parameter-path'),
                    style: QiaoyueTypography.mono(
                      fontSize: 12.5,
                      height: 18,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '复制路径',
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  icon: QiaoyueIcon(
                    QiaoyueIcons.copy,
                    size: 14,
                    color: qy.ink2,
                  ),
                  onPressed: () => _copyText(context, path, '复制路径'),
                ),
              ],
            ),
          ),
          if (content != null) ...[
            const QiaoyueDashedDivider(),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                primary: false,
                child: SelectionArea(
                  child: ToolCodeView(
                    code: content,
                    language: ChatCodeHighlighter.languageForPath(path),
                    startLine: 1,
                    textKey: const ValueKey('tool-parameter-content'),
                  ),
                ),
              ),
            ),
          ] else if (edits != null && edits.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            if (edits.every(
              (e) =>
                  e is Map<String, dynamic> &&
                  e['oldText'] is String &&
                  e['newText'] is String,
            ))
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  primary: false,
                  child: ToolDiffView(
                    lines: toolEditDiff(edits.cast<Map<String, dynamic>>()),
                    language: ChatCodeHighlighter.languageForPath(path),
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(
                  const JsonEncoder.withIndent('  ').convert(edits),
                  key: const ValueKey('tool-parameter-edits'),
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
}

class _HttpRequestCard extends StatelessWidget {
  const _HttpRequestCard({required this.record});

  final ToolCallRecord record;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final args = record.arguments;
    final method = (args['method'] as String? ?? 'GET').toUpperCase();
    final url = sanitizeHttpUrlForDisplay(args['url'] as String? ?? '');
    final rawHeaders = args['headers'];
    final headers = rawHeaders is Map
        ? sanitizeHttpHeadersForDisplay(rawHeaders)
        : rawHeaders;
    final body = args['body'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: qy.code,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: qy.inkBtn,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  method,
                  key: const ValueKey('tool-parameter-method'),
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    fontWeight: FontWeight.w600,
                    color: qy.onInkBtn,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SelectableText(
                  url,
                  key: const ValueKey('tool-parameter-url'),
                  style: QiaoyueTypography.mono(
                    fontSize: 12.5,
                    height: 18,
                    color: qy.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (headers != null) ...[
          const SizedBox(height: 8),
          _CodeParameterBlock(
            label: '请求头',
            name: 'headers',
            value: headers is String
                ? headers
                : const JsonEncoder.withIndent('  ').convert(headers),
          ),
        ],
        if (body != null && body.toString().isNotEmpty) ...[
          const SizedBox(height: 8),
          _CodeParameterBlock(
            label: '请求正文',
            name: 'body',
            value: body is String
                ? body
                : const JsonEncoder.withIndent('  ').convert(body),
          ),
        ],
      ],
    );
  }
}

class _GenericParameterList extends StatelessWidget {
  const _GenericParameterList({required this.record});

  final ToolCallRecord record;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final hasHeaderDescription = ToolCallDisplay.description(record) != null;
    final details = ToolPresentation.parameterDetails(record)
        .where(
          (d) =>
              d.value != '（未提供）' &&
              !(hasHeaderDescription && d.name == 'description'),
        )
        .toList();

    if (details.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          '该操作无需额外参数',
          style: TextStyle(fontSize: 13, color: qy.ink2),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, detail) in details.indexed) ...[
          if (detail.multiline)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
              child: _CodeParameterBlock(
                label: detail.label,
                name: detail.name,
                value: detail.value,
              ),
            )
          else ...[
            if (i > 0) const QiaoyueDashedDivider(),
            _MetaRow(
              label: detail.label,
              value: detail.value,
              valueKey: ValueKey('tool-parameter-${detail.name}'),
            ),
          ],
        ],
      ],
    );
  }
}

class _CodeParameterBlock extends StatelessWidget {
  const _CodeParameterBlock({
    required this.label,
    required this.name,
    required this.value,
  });

  final String label;
  final String name;
  final String value;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.ink2,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: '复制$label',
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  icon: QiaoyueIcon(
                    QiaoyueIcons.copy,
                    size: 14,
                    color: qy.ink2,
                  ),
                  onPressed: () => _copyText(context, value, '复制$label'),
                ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.all(12),
              child: SelectionArea(
                child: () {
                  final style = QiaoyueTypography.mono(
                    fontSize: 12,
                    height: 18,
                    color: qy.ink,
                  );
                  // 请求头 / 正文多为 JSON，按内容识别着色；识别不到保持纯文本。
                  return HighlightedCodeText(
                    value,
                    key: ValueKey('tool-parameter-$name'),
                    style: style,
                    highlightSpan: ChatCodeHighlighter.highlight(
                      context,
                      language: null,
                      code: value,
                      style: style,
                    ),
                  );
                }(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConfirmationFooter extends StatelessWidget {
  const _ConfirmationFooter({required this.grantScope, required this.onDecide});

  final PermissionGrantScope grantScope;
  final ValueChanged<ToolConfirmationOutcome> onDecide;

  @override
  Widget build(BuildContext context) {
    final allowLabel = grantScope == PermissionGrantScope.run
        ? '允许本轮操作'
        : '允许一次';
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 20;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 340 && !largeText) {
          return Row(
            children: [
              OutlinedButton.icon(
                key: const ValueKey('tool-confirm-stop'),
                onPressed: () => onDecide(ToolConfirmationOutcome.stopTask),
                icon: const QiaoyueIcon(QiaoyueIcons.stop, size: 15),
                label: const Text('停止任务'),
                style: AppControlStyle.secondaryOutlined(context, danger: true),
              ),
              const Spacer(),
              OutlinedButton(
                key: const ValueKey('tool-confirm-reject'),
                onPressed: () => onDecide(ToolConfirmationOutcome.reject),
                style: AppControlStyle.secondaryOutlined(context),
                child: const Text('拒绝'),
              ),
              const SizedBox(width: AppSpacing.s),
              FilledButton(
                key: const ValueKey('tool-confirm-allow'),
                onPressed: () => onDecide(
                  grantScope == PermissionGrantScope.run
                      ? ToolConfirmationOutcome.allowApplicationOperationsForRun
                      : ToolConfirmationOutcome.allowOnce,
                ),
                style: AppControlStyle.madderConfirm(context),
                child: Text(allowLabel),
              ),
            ],
          );
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    key: const ValueKey('tool-confirm-reject'),
                    onPressed: () => onDecide(ToolConfirmationOutcome.reject),
                    style: AppControlStyle.secondaryOutlined(context),
                    child: const Text('拒绝'),
                  ),
                ),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('tool-confirm-allow'),
                    onPressed: () => onDecide(
                      grantScope == PermissionGrantScope.run
                          ? ToolConfirmationOutcome
                                .allowApplicationOperationsForRun
                          : ToolConfirmationOutcome.allowOnce,
                    ),
                    style: AppControlStyle.madderConfirm(context),
                    child: Text(allowLabel),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.s),
            OutlinedButton.icon(
              key: const ValueKey('tool-confirm-stop'),
              onPressed: () => onDecide(ToolConfirmationOutcome.stopTask),
              icon: const QiaoyueIcon(QiaoyueIcons.stop, size: 15),
              label: const Text('停止任务'),
              style: AppControlStyle.secondaryOutlined(
                context,
                compact: true,
                danger: true,
              ),
            ),
          ],
        );
      },
    );
  }
}

Future<void> _copyText(BuildContext context, String text, String label) async {
  String feedback;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    feedback = '已$label';
  } on PlatformException {
    feedback = '复制失败，重试';
  }
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(buildAppSnackBar(content: Text(feedback)));
}
