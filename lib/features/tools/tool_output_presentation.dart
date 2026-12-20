import 'dart:convert';

import '../../../core/media/media_input_spec.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_source.dart';
import 'ask_question_presentation.dart';
import 'ask_question_tool.dart';
import 'browser_tool_presentation.dart';
import 'extension_tool_presentation.dart';
import 'subagent_tool_presentation.dart';
import 'tool_memory_history_panel.dart';
import 'tool_ui_spec_panel.dart';

/// 只解释已知内置工具的结果封装；原始记录与模型回填内容保持不变。
String presentToolOutput(ToolCallRecord record, String result) {
  final Object? decoded;
  try {
    decoded = jsonDecode(result);
  } on FormatException {
    return result;
  }
  if (record.source?.kind != ToolSourceKind.mcp &&
      decoded is Map<String, dynamic>) {
    switch (record.toolName) {
      case 'shell' || 'android_shell':
        if (decoded['taskId'] is String) {
          final status = decoded['status'] as String?;
          if (status == 'starting' ||
              status == 'running' ||
              status == 'stopping') {
            return '';
          }
          return _taskOutput(decoded);
        }
        if (decoded case {
          'stdout': final String out,
          'stderr': final String err,
        }) {
          return [
            if (out.isNotEmpty || err.isNotEmpty)
              '$out${out.isNotEmpty && !out.endsWith('\n') && err.isNotEmpty ? '\n' : ''}$err',
            if (out.isEmpty && err.isEmpty) '（无输出）',
            if (decoded['exitCode'] case final num code when code != 0)
              '退出码：$code',
            if (decoded['signal'] case final num signal) '终止信号：$signal',
            if (decoded['cancelled'] == true)
              decoded['terminationAcknowledged'] == false
                  ? '已请求停止，未收到完整退出回执'
                  : '命令已停止',
            if (decoded['timedOut'] == true) '命令执行超时',
            if (decoded['outputLimitExceeded'] == true)
              decoded['terminationAcknowledged'] == false
                  ? '输出达到上限，未收到完整退出回执'
                  : '输出达到上限，进程已停止',
            if (decoded['previewTruncated'] == true)
              record.artifacts.isEmpty ? '输出预览已截断' : '输出预览已截断，完整输出见附件',
            if (decoded['error'] case final String error) error,
            if (decoded['warning'] case final String warning) warning,
          ].join('\n\n');
        }
      case 'task_output':
      case 'task_stop':
        return _taskOutput(decoded);
      case 'task_list':
        if (decoded['tasks'] case final List tasks) {
          return tasks.isEmpty
              ? '没有后台任务'
              : [
                  for (final task in tasks)
                    if (task is Map<String, dynamic>) _taskOutput(task),
                  if (decoded['nextOffset'] != null) '还有更多任务',
                ].join('\n\n');
        }
      case 'install_packages':
        final parts = <String>[];
        if (decoded['profiles'] case final List profiles) {
          for (final entry in profiles) {
            if (entry is Map) {
              final label =
                  (entry['label'] as String?) ?? '${entry['id'] ?? '依赖'}';
              final version = entry['version'] as String?;
              parts.add(
                version != null && version.isNotEmpty
                    ? '$label：$version'
                    : label,
              );
            }
          }
        }
        if (decoded['outputTail'] case final List tail) {
          final lines = tail.whereType<String>().where(
            (s) => s.trim().isNotEmpty,
          );
          if (lines.isNotEmpty) parts.add(lines.join('\n'));
        }
        if (decoded['error'] case final String error when error.isNotEmpty) {
          parts.add(error);
        }
        if (parts.isNotEmpty) return parts.join('\n');
      case 'read_history':
        if (decoded['content'] case final String content) {
          return decoded['complete'] == false
              ? '$content\n\n…（历史记录尚未读完）'
              : content;
        }
        if (decoded['error'] case final String error when error.isNotEmpty) {
          return error;
        }
      case 'web_search' || 'web_fetch':
        if (decoded['error'] case final String error when error.isNotEmpty) {
          return error;
        }
        if (decoded['message'] case final String msg when msg.isNotEmpty) {
          return msg;
        }
      case r'$web_search':
        if (decoded['error'] case final String error when error.isNotEmpty) {
          return error;
        }
        return '已交由服务端执行联网搜索并返回结果';
      case 'read_memory' ||
          'write_memory' ||
          'update_memory' ||
          'delete_memory' ||
          'search_history' ||
          'read_conversation':
        final formatted = presentMemoryHistoryToolOutput(record, decoded);
        if (formatted != null) return formatted;
        if (decoded['error'] case final String error when error.isNotEmpty) {
          return error;
        }
        if (decoded['message'] case final String msg when msg.isNotEmpty) {
          return msg;
        }
        if (decoded['content'] case final String content) return content;
      case 'generate_image' || 'generate_video':
        if (decoded['error'] case final String error when error.isNotEmpty) {
          return error;
        }
        if (decoded['message'] case final String msg when msg.isNotEmpty) {
          return msg;
        }
        if (decoded['text'] case final String text when text.isNotEmpty) {
          return text;
        }
        return record.toolName == 'generate_image' ? '已生成图片' : '已生成视频';
      case 'read_file':
        if (decoded['type'] == 'image') {
          return _contentWithDetails('已读取图片', decoded, const {
            'type',
            'name',
            'mimeType',
            'width',
            'height',
          });
        }
        if (decoded['type'] == 'audio' || decoded['type'] == 'video') {
          final isAudio = decoded['type'] == 'audio';
          final parts = <String>[
            isAudio ? '已读取音频' : '已读取视频',
            if (decoded['name'] case final String name
                when name.trim().isNotEmpty)
              name.trim(),
            if (decoded['mimeType'] case final String mime
                when mime.trim().isNotEmpty)
              mime.trim(),
            if (decoded['size'] case final num size when size > 0)
              formatMediaBytes(size.toInt()),
            if (decoded['durationSeconds'] case final num sec when sec > 0)
              formatMediaDuration(sec.toDouble()),
          ];
          return parts.join(' · ');
        }
        if (decoded['text'] case final String content) {
          return _contentWithDetails(content, decoded, const {
            'text',
            'uri',
            'name',
            'mimeType',
            'size',
            'sha256',
          });
        }
      case 'video_metadata':
        if (decoded['type'] == 'video_metadata_result') {
          final dur = (decoded['duration_seconds'] as num?)?.toDouble();
          final w = (decoded['width'] as num?)?.toInt();
          final h = (decoded['height'] as num?)?.toInt();
          final fps = (decoded['source_fps'] as num?)?.toDouble();
          final hasAudio = decoded['has_audio'] == true;
          final parts = <String>[
            if (decoded['name'] case final String name
                when name.trim().isNotEmpty)
              name.trim(),
            if (dur != null && dur > 0) formatMediaDuration(dur),
            if (w != null && h != null && w > 0 && h > 0) '$w×$h',
            if (fps != null && fps > 0)
              '${fps.toStringAsFixed(fps % 1 == 0 ? 0 : 1)} fps',
            hasAudio ? '含音轨' : '无音轨',
          ];
          return parts.isEmpty ? '已读取视频元数据' : '视频信息 · ${parts.join(' · ')}';
        }
      case 'video_read':
        if (decoded['type'] == 'video_read_result') {
          final start = (decoded['start_seconds'] as num?)?.toDouble();
          final end = (decoded['end_seconds'] as num?)?.toDouble();
          final count = (decoded['frameCount'] as num?)?.toInt() ?? 0;
          final hasAudio = decoded['hasAudio'] == true;
          final parts = <String>[
            if (decoded['name'] case final String name
                when name.trim().isNotEmpty)
              name.trim(),
            if (start != null && end != null)
              '${formatMediaDuration(start)}–${formatMediaDuration(end)}',
            if (count > 0) '$count 帧画面',
            if (hasAudio) '含音频切片',
          ];
          return parts.isEmpty ? '已读取视频片段' : '已读取视频 · ${parts.join(' · ')}';
        }
      case 'list_files':
        final listing = _fileList(decoded);
        if (listing != null) return listing;
        if (decoded['reason'] case final String reason) return reason;
        if (decoded['error'] case final String error) return error;
      case 'read_skill' ||
          'manage_skill' ||
          'manage_mcp' ||
          'tool_search' ||
          'mcp_search' ||
          'mcp_resource' ||
          'mcp_prompt':
        final formatted = presentExtensionToolOutput(record, decoded);
        if (formatted != null) return formatted;
      case 'read_ui_spec':
        final formatted = presentUiSpecToolOutput(record, decoded);
        if (formatted != null) return formatted;
      case 'browser':
        final formatted = presentBrowserToolOutput(record, decoded);
        if (formatted != null) return formatted;
      case 'delegate_task':
        final formatted = presentSubagentToolOutput(record, decoded);
        if (formatted != null) return formatted;
      case AskQuestionTool.toolName:
        return formatAskQuestionOutputText(record);
    }
  }
  // 第三方工具和其他结构化结果不猜测字段含义，不丢弃返回值。
  return decoded is Map || decoded is List
      ? const JsonEncoder.withIndent('  ').convert(decoded)
      : result;
}

String _taskOutput(Map<String, dynamic> task) {
  final out = task['stdout'] is Map
      ? (task['stdout']['text'] as String? ?? '')
      : (task['stdout'] is String ? task['stdout'] as String : '');
  final err = task['stderr'] is Map
      ? (task['stderr']['text'] as String? ?? '')
      : (task['stderr'] is String ? task['stderr'] as String : '');
  final error = task['error'] as String?;

  final logParts = [
    if (out.isNotEmpty || err.isNotEmpty)
      '$out${out.isNotEmpty && !out.endsWith('\n') && err.isNotEmpty ? '\n' : ''}$err',
    if (out.isEmpty && err.isEmpty && error == null) '（无日志输出）',
    if (task['exitCode'] case final num code when code != 0) '退出码：$code',
    if (task['signal'] case final num signal) '终止信号：$signal',
    ?error,
  ];
  return logParts.join('\n\n');
}

String? _fileList(Map<String, dynamic> result) {
  final files = result['files'];
  if (files is! List) return null;
  final names = <String>[];
  for (final file in files) {
    if (file is! Map<String, dynamic>) return null;
    final name = file['name'] ?? file['path'];
    if (name is! String) return null;
    final directory = file['type'] == 'directory' || file['directory'] == true;
    final label = name.replaceAll('\r', r'\r').replaceAll('\n', r'\n');
    names.add('$label${directory && !label.endsWith('/') ? '/' : ''}');
  }
  return [
    if (names.isEmpty)
      result['total'] is num && (result['total'] as num) > 0
          ? '（没有更多文件）'
          : '（空目录）',
    ...names,
    if (result['nextOffset'] is num) '…（还有更多文件）',
    for (final key in ['warning', 'reason', 'error'])
      if (result[key] case final String notice when notice.isNotEmpty) notice,
  ].join('\n');
}

String _contentWithDetails(
  String content,
  Map<String, dynamic> result,
  Set<String> envelopeKeys,
) => [
  content.isEmpty ? '（空内容）' : content,
  for (final entry in result.entries)
    if (!envelopeKeys.contains(entry.key))
      '${entry.key}: ${toolValueText(entry.value)}',
].join('\n\n');

/// 文本保留实际换行；结构化值保留类型和层级，空字符串与 null 可区分。
String toolValueText(Object? value) => value is String && value.isNotEmpty
    ? value
    : const JsonEncoder.withIndent('  ').convert(value);
