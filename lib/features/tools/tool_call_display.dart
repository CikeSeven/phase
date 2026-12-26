import 'dart:convert';

import '../../../data/models/attachment.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/web_search_result.dart';
import 'application_tool_display.dart';
import 'ask_question_models.dart';
import 'ask_question_presentation.dart';
import 'ask_question_tool.dart';
import 'browser_tool_presentation.dart';
import 'extension_tool_presentation.dart';
import 'media_generation_presentation.dart';
import 'subagent_tool_presentation.dart';
import 'tool.dart';
import 'tool_builtin_panels.dart';
import 'tool_diff.dart';
import 'tool_media_panel.dart';
import 'tool_memory_history_panel.dart';
import 'tool_presentation.dart';
import 'tool_ui_spec_panel.dart';

/// 各工具按自身语义展示调用，不把内置工具渲染成参数表单。
class ToolCallDisplay {
  const ToolCallDisplay({
    this.call,
    this.metadata,
    this.diff,
    this.output,
    this.copyText,
    this.copyLabel = '复制调用',
    this.showScreenshots = false,
    this.webSearch,
    this.webFetch,
  });

  final String? call;
  final String? metadata;
  final List<ToolDiffLine>? diff;
  final String? output;
  final String? copyText;
  final String copyLabel;
  final bool showScreenshots;
  final WebSearchResult? webSearch;
  final WebFetchResult? webFetch;

  static bool isBuiltIn(ToolCallRecord record) =>
      record.source?.kind != ToolSourceKind.mcp;

  /// 内置工具调用时模型提供的简短目的；MCP 工具不解释其业务参数。
  static String? description(ToolCallRecord record) {
    if (!isBuiltIn(record)) return null;
    final raw = readToolDescription(record.arguments);
    if (raw == null) return null;
    if (isMemoryHistoryToolName(record.toolName)) {
      final redacted = redactMemoryHistoryText(raw);
      return redacted.isEmpty ? null : redacted;
    }
    return raw;
  }

  static String title(ToolCallRecord record) =>
      ApplicationToolDisplay.supports(record)
      ? ApplicationToolDisplay(record).title ??
            ToolPresentation.recordLabel(record)
      : ToolPresentation.recordLabel(record);

  static String? detail(ToolCallRecord record, {String? appName}) {
    if (!isBuiltIn(record)) return null;
    if (ApplicationToolDisplay.supports(record)) {
      return record.toolName == 'list_apps' ||
              (virtualDisplayTools.contains(record.toolName) &&
                  record.arguments['action'] == 'close')
          ? null
          : appName ??
                (record.toolName == 'capture_screen' ? '当前应用' : '应用名称不可用');
    }
    final args = record.arguments;
    return switch (record.toolName) {
      'wait_for_user' =>
        args['prompt'] is String ? args['prompt'] as String : null,
      'ask_question' => askQuestionToolDetail(record),
      'shell' || 'android_shell' =>
        args['command'] is String ? '\$ ${args['command']}' : null,
      'task_output' || 'task_stop' => null,
      'install_packages' => null,
      'write_file' ||
      'edit_file' ||
      'read_file' => args['path'] is String ? args['path'] as String : null,
      'video_metadata' => '探测视频元数据',
      'video_read' => videoReadToolDetail(record),
      'generate_image' || 'generate_video' => mediaGenerationDetail(record),
      'list_files' => args['path'] is String ? args['path'] as String : '.',
      'grep' ||
      'find' => args['pattern'] is String ? args['pattern'] as String : null,
      'read_skill' ||
      'manage_skill' ||
      'manage_mcp' ||
      'tool_search' ||
      'mcp_search' ||
      'mcp_call' ||
      'mcp_resource' ||
      'mcp_prompt' => extensionToolDetail(record),
      'read_ui_spec' => uiSpecToolDetail(record),
      'http_request' =>
        '${(args['method'] as String? ?? 'GET').toUpperCase()} ${sanitizeHttpUrlForDisplay('${args['url'] ?? ''}')}',
      'web_search' => (args['queries'] as List? ?? const []).join('；'),
      r'$web_search' =>
        args['query'] is String && (args['query'] as String).trim().isNotEmpty
            ? (args['query'] as String).trim()
            : (args['queries'] as List? ?? const []).isNotEmpty
            ? (args['queries'] as List).join('；')
            : '服务端联网搜索',
      'web_fetch' =>
        args['url'] is String
            ? sanitizeHttpUrlForDisplay(args['url'] as String)
            : null,
      'read_memory' ||
      'write_memory' ||
      'update_memory' ||
      'delete_memory' ||
      'search_history' ||
      'read_conversation' => memoryHistoryToolDetail(record),
      'browser' => browserToolDetail(record),
      'delegate_task' => subagentToolDetail(record),
      _ => null,
    };
  }

  static final Expando<ToolCallDisplay> _recordCache = Expando<ToolCallDisplay>(
    'ToolCallDisplay.recordCache',
  );

  /// 延迟生成可复制正文（超大 diff 仅在实际点击复制时再拼接，避免渲染期分配数千行副本）。
  String? resolveCopyText() {
    if (copyText != null) return copyText;
    final lines = diff;
    if (lines != null) {
      return lines.map((line) => line.display).join('\n');
    }
    return output;
  }

  factory ToolCallDisplay.fromRecord(ToolCallRecord record) {
    final cached = _recordCache[record];
    if (cached != null) return cached;
    final built = _buildFromRecord(record);
    _recordCache[record] = built;
    return built;
  }

  static ToolCallDisplay _buildFromRecord(ToolCallRecord record) {
    final args = record.arguments;
    if (ApplicationToolDisplay.supports(record)) {
      final app = ApplicationToolDisplay(record);
      return ToolCallDisplay(
        call: app.call,
        output: app.output(
          record.result ?? ToolPresentation.outputText(record),
        ),
        showScreenshots: app.showScreenshots,
      );
    }
    final output = ToolPresentation.outputText(record);
    if (isBuiltIn(record)) {
      switch (record.toolName) {
        case 'web_search':
          return ToolCallDisplay(
            output: output,
            webSearch: WebSearchResult.tryParse(record.result),
          );
        case r'$web_search':
          return ToolCallDisplay(output: output);
        case 'web_fetch':
          return ToolCallDisplay(
            output: output,
            webFetch: WebFetchResult.tryParse(record.result),
          );
        case 'browser':
          final rawResult = record.result;
          final effectiveOutput =
              (rawResult != null && rawResult.isNotEmpty) ||
                  record.status == ToolCallStatus.failed ||
                  record.errorCode == 'storageError'
              ? output
              : null;
          return ToolCallDisplay(
            output: effectiveOutput,
            showScreenshots:
                args['action'] == 'screenshot' && record.artifacts.isNotEmpty,
          );
        case 'generate_image' || 'generate_video':
          final vm = parseMediaGenerationRecord(record);
          return ToolCallDisplay(
            call: vm.prompt.isNotEmpty ? vm.prompt : null,
            output: output.isNotEmpty ? output : null,
            copyText: vm.prompt.isNotEmpty
                ? vm.prompt
                : (vm.taskId ?? (output.isNotEmpty ? output : null)),
            copyLabel: record.toolName == 'generate_image'
                ? '复制生图提示词'
                : '复制视频提示词',
            showScreenshots:
                record.toolName == 'generate_image' &&
                record.artifacts.isNotEmpty,
          );
        case 'wait_for_user':
          if (args['prompt'] case final String prompt) {
            return ToolCallDisplay(
              call: prompt,
              output: record.status == ToolCallStatus.executing
                  ? '等待你操作，完成后点击继续'
                  : output,
            );
          }
        case AskQuestionTool.toolName:
          final questions = normalizeAskQuestions(args);
          final promptText = formatAskQuestionPromptText(questions);
          final answerText = record.status == ToolCallStatus.executing
              ? '等待你回答'
              : formatAskQuestionOutputText(record);
          return ToolCallDisplay(
            call: promptText.isEmpty ? null : promptText,
            output: answerText.isEmpty ? null : answerText,
            copyText: answerText.isNotEmpty ? answerText : promptText,
            copyLabel: record.status == ToolCallStatus.succeeded
                ? '复制回答'
                : '复制问题',
          );
        case 'shell' || 'android_shell':
          if (args['command'] case final String command) {
            return ToolCallDisplay(
              call: '\$ $command',
              copyText: command,
              copyLabel: '复制命令',
              output: output.isEmpty ? null : output,
            );
          }
        case 'task_output':
          return ToolCallDisplay(
            call: null,
            output: output.isEmpty ? '（无日志输出）' : output,
            copyText: output,
            copyLabel: '复制日志',
          );
        case 'install_packages':
          return ToolCallDisplay(call: '安装开发依赖', output: output);
        case 'write_file':
          if (args['content'] case final String content) {
            return ToolCallDisplay(
              diff: toolWriteDiff(content),
              copyText: content,
              copyLabel: '复制文件内容',
              output: _writeNotice(record, output),
            );
          }
        case 'edit_file':
          if (args['edits'] case final List edits when edits.isNotEmpty) {
            if (edits.every(
              (edit) =>
                  edit is Map<String, dynamic> &&
                  edit['oldText'] is String &&
                  edit['newText'] is String,
            )) {
              final diff = toolEditDiff(edits.cast<Map<String, dynamic>>());
              return ToolCallDisplay(
                diff: diff,
                // 中小型 diff 保持兼容字段；超大 diff（> 120 行）推迟到点击复制时由 resolveCopyText 生成。
                copyText: diff.length <= 120
                    ? diff.map((line) => line.display).join('\n')
                    : null,
                copyLabel: '复制差异',
                output: _writeNotice(record, output),
              );
            }
          }
        case 'read_file':
          return ToolCallDisplay(
            metadata: [
              if (args['offset'] != null) '起始位置 ${args['offset']}',
              if (args['limit'] != null) '最多 ${args['limit']} 项',
            ].where((s) => s.isNotEmpty).join(' · '),
            output: output,
            showScreenshots: _isImageRead(record),
          );
        case 'video_metadata' || 'video_read':
          return ToolCallDisplay(output: output);
        case 'list_files':
          return ToolCallDisplay(output: output);
        case 'read_skill' ||
            'read_ui_spec' ||
            'manage_skill' ||
            'manage_mcp' ||
            'tool_search' ||
            'mcp_search' ||
            'mcp_call' ||
            'mcp_resource' ||
            'mcp_prompt' ||
            'delegate_task':
          final rawResult = record.result;
          final effectiveOutput =
              (rawResult != null && rawResult.isNotEmpty) ||
                  record.status == ToolCallStatus.failed ||
                  record.errorCode == 'storageError'
              ? output
              : null;
          return ToolCallDisplay(output: effectiveOutput);
        case 'grep':
        case 'find':
          return ToolCallDisplay(
            metadata: [
              args['path'] is String ? args['path'] as String : '.',
              if (args['glob'] case final String glob) glob,
              if (args['ignoreCase'] == true) '忽略大小写',
              if (args['literal'] == true) '字面匹配',
              if (args['context'] case final int context) '前后文 $context 行',
              if (args['limit'] case final int limit) '最多 $limit 项',
            ].join(' · '),
            copyText: args['pattern'] is String
                ? args['pattern'] as String
                : null,
            copyLabel: '复制搜索模式',
            output: output,
          );
        case 'task_list':
          return ToolCallDisplay(
            call: args['activeOnly'] == true ? '仅查看运行中后台任务' : null,
            output: output,
          );
        case 'task_stop':
          return ToolCallDisplay(
            call: args['taskId'] is String ? '停止后台任务' : null,
            output: output,
          );
        case 'read_history':
          return ToolCallDisplay(output: output);
        case 'search_history':
          return ToolCallDisplay(
            call: args['query'] is String
                ? '搜索：${redactMemoryHistoryText(args['query'] as String)}'
                : null,
            output: redactMemoryHistoryText(output),
          );
        case 'read_conversation':
          return ToolCallDisplay(output: redactMemoryHistoryText(output));
        case 'system_info':
          return ToolCallDisplay(output: output);
        case 'read_memory':
          return ToolCallDisplay(
            call: args['query'] is String
                ? '检索：${redactMemoryHistoryText(args['query'] as String)}'
                : null,
            output: redactMemoryHistoryText(output),
          );
        case 'write_memory' || 'update_memory':
          return ToolCallDisplay(
            call: args['content'] is String
                ? redactMemoryHistoryText(args['content'] as String)
                : null,
            output: redactMemoryHistoryText(output),
          );
        case 'delete_memory':
          final targetId = args['id'] is String
              ? (args['id'] as String).trim()
              : '';
          final prefix = targetId.isEmpty ? '删除指定记忆' : '删除记忆 $targetId';
          return ToolCallDisplay(
            call: args['suppress'] == true ? '$prefix 并记录遗忘抑制' : prefix,
            output: redactMemoryHistoryText(output),
          );
        case 'http_request':
          final body = args['body'];
          final safeHeaders = args['headers'] is Map
              ? sanitizeHttpHeadersForDisplay(args['headers'] as Map)
              : const <String, String>{};
          return ToolCallDisplay(
            call: [
              for (final entry in safeHeaders.entries)
                '${entry.key}: ${entry.value}',
              if (body is String && body.isNotEmpty) body,
            ].join('\n'),
            output: output,
          );
      }
    }
    final visibleArgs = isBuiltIn(record) ? stripToolDescription(args) : args;
    return ToolCallDisplay(
      call: visibleArgs.isEmpty
          ? null
          : const JsonEncoder.withIndent('  ').convert(visibleArgs),
      output: output,
    );
  }

  static String? _writeNotice(ToolCallRecord record, String output) {
    if (record.status != ToolCallStatus.succeeded) {
      return ToolPresentation.isInFlight(record.status) ? null : output;
    }
    final raw = record.result;
    if (raw == null || raw.isEmpty) return null;
    try {
      if (jsonDecode(raw) case final Map result) {
        final notices = [
          for (final key in ['warning', 'reason', 'error', 'extractionError'])
            if (result[key] case final String notice) notice,
        ];
        return notices.isEmpty ? null : notices.join('\n');
      }
    } on FormatException {
      // 本地文件成功回执是文本；警告和失败仍保留原文。
    }
    return raw.startsWith('已写入「') || raw.startsWith('已替换 ') ? null : output;
  }

  static bool _isImageRead(ToolCallRecord record) {
    try {
      final result = jsonDecode(record.result ?? '');
      return result is Map<String, dynamic> && result['type'] == 'image';
    } on FormatException {
      return false;
    }
  }

  static final Expando<_ShellArtifactMeta> _shellArtifactCache =
      Expando<_ShellArtifactMeta>('ToolCallDisplay.shellArtifactCache');

  static _ShellArtifactMeta _shellMetaFor(ToolCallRecord record) {
    final cached = _shellArtifactCache[record];
    if (cached != null) return cached;
    var previewTruncated = false;
    var outputIncomplete = false;
    int? stdoutBytes;
    int? stderrBytes;
    final raw = record.result;
    if (raw != null && raw.isNotEmpty) {
      try {
        if (jsonDecode(raw) case final Map result) {
          previewTruncated = result['previewTruncated'] == true;
          outputIncomplete = result['outputIncomplete'] == true;
          if (result['stdout'] case final String text) {
            stdoutBytes = utf8.encode(text).length;
          }
          if (result['stderr'] case final String text) {
            stderrBytes = utf8.encode(text).length;
          }
        }
      } on FormatException {
        // 不根据文件名隐藏未识别的结果。
      }
    }
    final meta = _ShellArtifactMeta(
      previewTruncated: previewTruncated,
      outputIncomplete: outputIncomplete,
      stdoutBytes: stdoutBytes,
      stderrBytes: stderrBytes,
    );
    _shellArtifactCache[record] = meta;
    return meta;
  }

  /// 已完整显示的命令日志不再重复列成文件，用户生成的产物仍保留。
  static String? artifactLabel(ToolCallRecord record, Attachment artifact) {
    if (isBuiltIn(record) && (record.toolName == 'shell')) {
      final isStdout = artifact.name == '${record.id}-stdout.txt';
      final isStderr = !isStdout && artifact.name == '${record.id}-stderr.txt';
      if (isStdout || isStderr) {
        final meta = _shellMetaFor(record);
        final byteLength = isStdout ? meta.stdoutBytes : meta.stderrBytes;
        if (byteLength != null) {
          // UTF-8 在预览边界被截开时，替换字符可能比原字节更长。
          // 明确截断的日志不能靠重编码长度判断为已完整展示。
          if (!meta.previewTruncated && artifact.size <= byteLength) {
            return null;
          }
          if (meta.outputIncomplete) {
            return isStdout ? '已收集的命令输出' : '已收集的错误输出';
          }
          return isStdout ? '完整命令输出' : '完整错误输出';
        }
      }
    }
    return artifact.name;
  }
}

class _ShellArtifactMeta {
  const _ShellArtifactMeta({
    required this.previewTruncated,
    required this.outputIncomplete,
    required this.stdoutBytes,
    required this.stderrBytes,
  });

  final bool previewTruncated;
  final bool outputIncomplete;
  final int? stdoutBytes;
  final int? stderrBytes;
}
