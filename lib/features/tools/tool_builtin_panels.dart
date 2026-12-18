import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_linear_progress_indicator.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import '../workspace/dependency_profiles.dart';
import 'tool_call_display.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';
import '../../core/widgets/icons/icons.dart';

/// 脱敏 HTTP URL：剥离用户信息、查询参数与片段，避免凭据参数暴露在卡片或确认底板。
String sanitizeHttpUrlForDisplay(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    final cut = trimmed.indexOf('?');
    return cut >= 0 ? '${trimmed.substring(0, cut)}?…' : trimmed;
  }
  final clean = Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();
  return uri.hasQuery ? '$clean?…' : clean;
}

bool _isSensitiveHeaderName(String name) {
  final lower = name.trim().toLowerCase();
  return lower == 'authorization' ||
      lower == 'proxy-authorization' ||
      lower == 'cookie' ||
      lower == 'set-cookie' ||
      lower.contains('api-key') ||
      lower.contains('apikey') ||
      lower.contains('token') ||
      lower.contains('secret') ||
      lower.contains('password') ||
      lower.endsWith('-key') ||
      lower == 'key';
}

/// 脱敏 HTTP 请求头：敏感鉴权/密钥头仅展示键名与掩码值 `***`。
Map<String, String> sanitizeHttpHeadersForDisplay(Map<dynamic, dynamic> raw) {
  return {
    for (final entry in raw.entries)
      '${entry.key}': _isSensitiveHeaderName('${entry.key}')
          ? '***'
          : '${entry.value}',
  };
}

Map<String, dynamic>? _decodeMap(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

Widget _builtinErrorBanner(
  BuildContext context,
  String message, {
  Key? textKey,
}) {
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
            padding: const EdgeInsets.only(top: 2),
            child: QiaoyueIcon(QiaoyueIcons.error, size: 15, color: qy.err),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message.isEmpty ? '执行失败' : message,
              key: textKey,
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

/// 依赖安装结构化面板（`install_packages`），同时复用于聊天卡片与确认底板。
class ToolInstallPackagesPanel extends StatelessWidget {
  const ToolInstallPackagesPanel({
    super.key,
    required this.record,
    required this.output,
  });

  final ToolCallRecord record;
  final String output;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final data = _decodeMap(record.result);
    final awaiting = record.status == ToolCallStatus.awaitingConfirmation;
    final executing =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared;
    final failed = record.status == ToolCallStatus.failed;
    final succeeded = record.status == ToolCallStatus.succeeded;

    final rawProfiles = data?['profiles'];
    final items = <({String label, String? version})>[
      if (rawProfiles is List && rawProfiles.isNotEmpty)
        for (final entry in rawProfiles)
          if (entry is Map)
            (
              label: (entry['label'] as String?) ?? '${entry['id'] ?? '依赖'}',
              version: entry['version'] as String?,
            )
          else
            (label: '$entry', version: null)
      else
        for (final profile in DependencyProfile.all)
          (label: profile.label, version: null),
    ];
    final tail = (data?['outputTail'] as List? ?? const [])
        .whereType<String>()
        .where((line) => line.trim().isNotEmpty)
        .toList();

    final statusLabel = awaiting
        ? '待安装'
        : executing
        ? '安装中…'
        : succeeded
        ? '已就绪'
        : failed
        ? '安装失败'
        : ToolPresentation.statusLabel(record.status);
    final pillTone = succeeded
        ? QiaoyuePillTone.ready
        : failed
        ? QiaoyuePillTone.warning
        : awaiting || executing
        ? QiaoyuePillTone.progress
        : QiaoyuePillTone.neutral;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (failed) ...[
          _builtinErrorBanner(
            context,
            output.isNotEmpty ? output : '开发依赖安装失败',
            textKey: ValueKey('tool-result-${record.id}'),
          ),
          const SizedBox(height: 8),
        ],
        Container(
          decoration: BoxDecoration(
            color: qy.surface,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                color: qy.code,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    QiaoyueIcon(QiaoyueIcons.package, size: 14, color: qy.ink2),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'Ubuntu 开发依赖组件',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                    ),
                    QiaoyueStatusPill(label: statusLabel, tone: pillTone),
                  ],
                ),
              ),
              const QiaoyueDashedDivider(),
              ToolPanelScrollBox(
                defaultMaxHeight: 180,
                previewMaxHeight: tail.isNotEmpty ? 84 : 108,
                pinnedMaxHeight: 260,
                padding: const EdgeInsets.all(10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < items.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              items[i].label,
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 18 / 12.5,
                                fontWeight: FontWeight.w500,
                                color: qy.ink,
                              ),
                            ),
                          ),
                          if (items[i].version != null &&
                              items[i].version!.isNotEmpty)
                            Flexible(
                              child: Text(
                                items[i].version!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: QiaoyueTypography.mono(
                                  fontSize: 11.5,
                                  height: 16,
                                  color: qy.ink2,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (executing) ...[
                      const SizedBox(height: 10),
                      AppLinearProgressIndicator(value: null, color: qy.accent),
                    ],
                  ],
                ),
              ),
              if (tail.isNotEmpty) ...[
                const QiaoyueDashedDivider(),
                ToolPanelScrollBox(
                  defaultMaxHeight: 140,
                  previewMaxHeight: 96,
                  pinnedMaxHeight: 260,
                  padding: const EdgeInsets.all(10),
                  child: Text(
                    tail.join('\n'),
                    key: failed ? null : ValueKey('tool-result-${record.id}'),
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink2,
                    ),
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

/// 网页搜索 / 网页抓取待确认与失败态预览卡片（`web_search` / `web_fetch`）。
class ToolWebPreviewPanel extends StatelessWidget {
  const ToolWebPreviewPanel({
    super.key,
    required this.record,
    required this.output,
    this.runningPlaceholder,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final failed = record.status == ToolCallStatus.failed;
    final awaiting = record.status == ToolCallStatus.awaitingConfirmation;
    final inFlight = ToolPresentation.isInFlight(record.status);
    final isSearch =
        record.toolName == 'web_search' || record.toolName == r'$web_search';
    final rawQuery = record.arguments['query'];
    final queries = [
      if (rawQuery is String && rawQuery.trim().isNotEmpty) rawQuery.trim(),
      ...(record.arguments['queries'] as List? ?? const [])
          .whereType<String>()
          .where((q) => q.trim().isNotEmpty),
    ];
    final rawUrl = record.arguments['url'] as String? ?? '';
    final safeUrl = sanitizeHttpUrlForDisplay(rawUrl);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (failed) ...[
          _builtinErrorBanner(
            context,
            output.isNotEmpty ? output : (isSearch ? '网页搜索失败' : '读取网页失败'),
            textKey: ValueKey('tool-result-${record.id}'),
          ),
          if (queries.isNotEmpty || safeUrl.isNotEmpty)
            const SizedBox(height: 8),
        ],
        if (awaiting || (inFlight && runningPlaceholder == null) || failed)
          Container(
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: ToolPanelScrollBox(
              defaultMaxHeight: 180,
              previewMaxHeight: 108,
              pinnedMaxHeight: 320,
              padding: const EdgeInsets.all(10),
              child: isSearch
                  ? Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final q in queries)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: qy.surface,
                              borderRadius: AppRadius.tagAll,
                              border: Border.all(color: qy.line),
                            ),
                            child: Text(
                              q,
                              style: TextStyle(
                                fontSize: 12,
                                height: 17 / 12,
                                color: qy.ink,
                              ),
                            ),
                          ),
                        if (queries.isEmpty)
                          Text(
                            '网页检索',
                            style: TextStyle(fontSize: 12.5, color: qy.ink2),
                          ),
                      ],
                    )
                  : Row(
                      children: [
                        QiaoyueIcon(
                          QiaoyueIcons.webFetch,
                          size: 14,
                          color: qy.ink2,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            safeUrl.isEmpty ? '（未指定网页地址）' : safeUrl,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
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
          )
        else if (inFlight && runningPlaceholder != null)
          runningPlaceholder!
        else if (output.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.innerAll,
              border: Border.all(color: qy.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: ToolPanelScrollBox(
              defaultMaxHeight: 200,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              padding: const EdgeInsets.all(10),
              child: SelectionArea(
                child: Text(
                  output,
                  key: ValueKey('tool-result-${record.id}'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 18 / 12.5,
                    color: qy.ink3,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 历史详情读取面板（`read_history`）。
class ToolReadHistoryPanel extends StatelessWidget {
  const ToolReadHistoryPanel({
    super.key,
    required this.record,
    required this.output,
    this.runningPlaceholder,
    this.onCopy,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final failed = record.status == ToolCallStatus.failed;
    final inFlight = ToolPresentation.isInFlight(record.status);
    final data = _decodeMap(record.result);
    final content = (data?['content'] as String?) ?? output;
    final complete = data?['complete'] != false;

    if (failed) {
      return _builtinErrorBanner(
        context,
        output.isNotEmpty ? output : '读取历史详情失败',
        textKey: ValueKey('tool-result-${record.id}'),
      );
    }
    if (inFlight && content.isEmpty && runningPlaceholder != null) {
      return runningPlaceholder!;
    }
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
          Container(
            color: qy.code,
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.history, size: 14, color: qy.ink2),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    '历史片段',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                QiaoyueStatusPill(
                  label: complete ? '完整' : '分段',
                  tone: QiaoyuePillTone.neutral,
                ),
                if (onCopy != null && content.isNotEmpty)
                  IconButton(
                    tooltip: '复制历史内容',
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 14,
                      color: qy.ink2,
                    ),
                    onPressed: () => onCopy!(content, '复制历史内容'),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ToolPanelScrollBox(
            defaultMaxHeight: 220,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            padding: const EdgeInsets.all(10),
            child: SelectionArea(
              child: Text(
                content.isEmpty ? '（无内容）' : content,
                key: ValueKey('tool-result-${record.id}'),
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
}

/// 后台任务面板（`task_list` / `task_output` / `task_stop`）。
class ToolTaskPanel extends StatelessWidget {
  const ToolTaskPanel({
    super.key,
    required this.record,
    required this.output,
    this.runningPlaceholder,
    this.onCopy,
  });

  final ToolCallRecord record;
  final String output;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;

  static String _taskStatusLabel(String? raw) => switch (raw) {
    'starting' => '启动中',
    'running' => '运行中',
    'stopping' => '停止中',
    'exited' => '已结束',
    'stopped' => '已停止',
    'timedOut' => '已超时',
    'failed' => '已失败',
    _ => raw ?? '未知',
  };

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final failed = record.status == ToolCallStatus.failed;
    final inFlight = ToolPresentation.isInFlight(record.status);
    final data = _decodeMap(record.result);

    if (failed) {
      return _builtinErrorBanner(
        context,
        output.isNotEmpty ? output : '后台任务操作失败',
        textKey: ValueKey('tool-result-${record.id}'),
      );
    }
    if (inFlight &&
        data == null &&
        output.isEmpty &&
        runningPlaceholder != null) {
      return runningPlaceholder!;
    }

    if (record.toolName == 'task_list' && data?['tasks'] is List) {
      final tasks = (data!['tasks'] as List).whereType<Map>().toList();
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
            Container(
              color: qy.code,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  QiaoyueIcon(QiaoyueIcons.checklist, size: 14, color: qy.ink2),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '后台任务列表',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: qy.ink,
                      ),
                    ),
                  ),
                  Text(
                    '${tasks.length} 项',
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                ],
              ),
            ),
            const QiaoyueDashedDivider(),
            if (tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  '当前没有后台任务',
                  key: ValueKey('tool-result-${record.id}'),
                  style: TextStyle(fontSize: 12.5, color: qy.ink2),
                ),
              )
            else
              ToolPanelScrollBox(
                defaultMaxHeight: 220,
                previewMaxHeight: 108,
                pinnedMaxHeight: 420,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < tasks.length; i++) ...[
                      if (i > 0) const QiaoyueDashedDivider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                (tasks[i]['title'] as String?) ??
                                    (tasks[i]['command'] as String?) ??
                                    '后台任务',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 18 / 12.5,
                                  color: qy.ink,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            QiaoyueStatusPill(
                              label: _taskStatusLabel(
                                tasks[i]['status'] as String?,
                              ),
                              tone: tasks[i]['status'] == 'running'
                                  ? QiaoyuePillTone.progress
                                  : tasks[i]['status'] == 'failed'
                                  ? QiaoyuePillTone.warning
                                  : QiaoyuePillTone.neutral,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      );
    }

    final title = (data?['title'] as String?) ?? '后台任务输出';
    final statusStr = _taskStatusLabel(data?['status'] as String?);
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
          Container(
            color: qy.code,
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
            child: Row(
              children: [
                QiaoyueIcon(
                  record.toolName == 'task_stop'
                      ? QiaoyueIcons.stop
                      : QiaoyueIcons.logs,
                  size: 14,
                  color: qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                if (data?['status'] is String)
                  QiaoyueStatusPill(
                    label: statusStr,
                    tone: QiaoyuePillTone.neutral,
                  ),
                if (onCopy != null && output.isNotEmpty)
                  IconButton(
                    tooltip: '复制日志',
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 14,
                      color: qy.ink2,
                    ),
                    onPressed: () => onCopy!(output, '复制日志'),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ToolPanelScrollBox(
            defaultMaxHeight: 220,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            padding: const EdgeInsets.all(10),
            child: SelectionArea(
              child: Text(
                output.isEmpty ? '（无日志输出）' : output,
                key: ValueKey('tool-result-${record.id}'),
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
}

/// 媒体生成（`generate_image` / `generate_video`）、等待用户（`wait_for_user`）、
/// 时间时区（`system_info`）与无障碍基础工具的结构化巧月面板。
class ToolStructuredInfoPanel extends StatelessWidget {
  const ToolStructuredInfoPanel({
    super.key,
    required this.record,
    required this.display,
    this.runningPlaceholder,
    this.onCopy,
  });

  final ToolCallRecord record;
  final ToolCallDisplay display;
  final Widget? runningPlaceholder;
  final void Function(String text, String label)? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final failed = record.status == ToolCallStatus.failed;
    final awaiting = record.status == ToolCallStatus.awaitingConfirmation;
    final inFlight = ToolPresentation.isInFlight(record.status);
    final call = display.call?.trim() ?? '';
    final output = display.output?.trim() ?? '';

    if (failed && call.isEmpty) {
      return _builtinErrorBanner(
        context,
        output.isNotEmpty ? output : '执行失败',
        textKey: ValueKey('tool-result-${record.id}'),
      );
    }
    if (inFlight && !awaiting && call.isEmpty && output.isEmpty) {
      return runningPlaceholder ?? const SizedBox.shrink();
    }

    final headerLabel = switch (record.toolName) {
      'generate_image' => '生图提示词',
      'generate_video' => '视频提示词',
      'wait_for_user' => '等待你完成操作',
      'system_info' => '本地时间与时区',
      'list_apps' => '应用列表',
      'inspect_ui' => '界面控件树',
      'click_node' || 'scroll' || 'input_text' => '控件交互',
      _ => ToolPresentation.toolLabel(record.toolName),
    };
    final metaTags = <String>[
      if (record.arguments['aspectRatio'] case final String r when r.isNotEmpty)
        r,
      if (record.arguments['resolution'] case final String r when r.isNotEmpty)
        r,
      if (record.arguments['duration'] case final num d) '${d}s',
    ];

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
          Container(
            color: qy.code,
            padding: const EdgeInsets.fromLTRB(10, 2, 4, 2),
            constraints: const BoxConstraints(minHeight: 36),
            child: Row(
              children: [
                QiaoyueIcon(
                  ToolPresentation.icon(record.toolName),
                  size: 14,
                  color: qy.ink2,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    headerLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
                for (final tag in metaTags) ...[
                  const SizedBox(width: 6),
                  QiaoyueStatusPill(label: tag, tone: QiaoyuePillTone.neutral),
                ],
                if (call.isNotEmpty && onCopy != null)
                  IconButton(
                    tooltip: display.copyLabel,
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 15,
                      color: qy.ink2,
                    ),
                    onPressed: () => onCopy!(
                      display.resolveCopyText() ?? call,
                      display.copyLabel,
                    ),
                  ),
              ],
            ),
          ),
          if (call.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 160,
              previewMaxHeight: output.isNotEmpty || failed ? 72 : 108,
              pinnedMaxHeight: output.isNotEmpty || failed ? 200 : 420,
              padding: const EdgeInsets.all(10),
              child: Text(
                call,
                key: ValueKey('tool-arguments-${record.id}'),
                style: QiaoyueTypography.mono(
                  fontSize: 12.5,
                  height: 19,
                  color: qy.ink,
                ),
              ),
            ),
          ],
          if (failed) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.all(10),
              child: _builtinErrorBanner(
                context,
                output.isNotEmpty ? output : '执行失败',
                textKey: ValueKey('tool-result-${record.id}'),
              ),
            ),
          ] else if (output.isNotEmpty) ...[
            const QiaoyueDashedDivider(),
            ToolPanelScrollBox(
              defaultMaxHeight: 200,
              previewMaxHeight: 108,
              pinnedMaxHeight: 420,
              padding: const EdgeInsets.all(10),
              child: SelectionArea(
                child: Text(
                  output,
                  key: ValueKey('tool-result-${record.id}'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 19 / 12.5,
                    color: qy.ink3,
                  ),
                ),
              ),
            ),
          ] else if (inFlight && !awaiting && runningPlaceholder != null) ...[
            const QiaoyueDashedDivider(),
            Padding(
              padding: const EdgeInsets.all(10),
              child: runningPlaceholder!,
            ),
          ],
        ],
      ),
    );
  }
}
