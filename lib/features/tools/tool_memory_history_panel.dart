import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/tool_call_record.dart';
import 'tool_panel_scroll_box.dart';

/// 记忆与跨会话历史工具的统一展示辅助与巧月结构化面板。
///
/// 职责边界：
/// - 输入：`read_memory` / `write_memory` / `update_memory` / `delete_memory` /
///   `search_history` / `read_conversation` 的 [ToolCallRecord]；
/// - 输出：纯中文单行摘要、纯文本回执拆包与结构化巧月卡片/确认底板视图（无原始 JSON 倾倒）；
/// - 副作用：仅通过 [onCopy] 回调触发复制。

String memoryScopeDisplayLabel(String? raw) => switch (raw) {
  'global' => '全局记忆',
  'assistant' => '助手记忆',
  'project' => '项目记忆',
  _ => '长期记忆',
};

String memoryCategoryDisplayLabel(String? raw) {
  if (raw == null || raw.isEmpty) return '';
  return MemoryCategory.fromName(raw).label;
}

String? memoryHistoryToolDetail(ToolCallRecord record) {
  final args = record.arguments;
  switch (record.toolName) {
    case 'read_memory':
      final query = (args['query'] as String?)?.trim() ?? '';
      final cat = args['category'] is String
          ? memoryCategoryDisplayLabel(args['category'] as String)
          : '';
      if (query.isNotEmpty) return '「$query」${cat.isEmpty ? '' : ' · $cat'}';
      return cat.isEmpty ? '全部有效记忆' : cat;
    case 'write_memory':
      final scope = memoryScopeDisplayLabel(args['scope'] as String?);
      final content = (args['content'] as String?)?.trim() ?? '';
      return content.isEmpty ? scope : '$scope · ${_compact(content, 44)}';
    case 'update_memory':
      final content = (args['content'] as String?)?.trim() ?? '';
      if (args['mergeIds'] is List && (args['mergeIds'] as List).isNotEmpty) {
        return '合并 ${(args['mergeIds'] as List).length + 1} 条记忆';
      }
      if (args['enabled'] == false) return '停用记忆';
      if (args['enabled'] == true && content.isEmpty) return '启用记忆';
      if (args['pinned'] == true && content.isEmpty) return '置顶记忆';
      if (args['pinned'] == false && content.isEmpty) return '取消置顶';
      return content.isEmpty ? '更新记忆' : _compact(content, 44);
    case 'delete_memory':
      return args['suppress'] == true ? '删除并记录遗忘抑制' : '删除指定记忆';
    case 'search_history':
      final query = (args['query'] as String?)?.trim() ?? '';
      return query.isEmpty ? null : '「$query」';
    case 'read_conversation':
      final decoded = _decodeReadConversationPayload(record.result);
      final title = decoded?['conversationTitle'] as String?;
      if (title != null && title.trim().isNotEmpty) return title.trim();
      return '回读授权历史会话';
    default:
      return null;
  }
}

/// 将 6 个记忆/跨会话工具的结构化回执转为自然中文文本（供复制与兜底纯文本展示）。
String? presentMemoryHistoryToolOutput(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  switch (record.toolName) {
    case 'read_memory':
      final list = decoded['memories'] as List? ?? decoded['items'] as List?;
      if (list == null) return null;
      if (list.isEmpty) return '没有匹配的已启用记忆。';
      final lines = <String>[
        '匹配的记忆（共 ${list.length} 条）：',
        for (final item in list)
          if (item is Map)
            '- [${memoryScopeDisplayLabel((item['scopeType'] ?? item['scope']) as String?)}] ${item['content'] ?? ''}',
      ];
      return lines.join('\n');
    case 'write_memory' || 'update_memory' || 'delete_memory':
      final message = decoded['message'] as String?;
      final content = decoded['content'] as String?;
      final conflicts = decoded['conflicts'] as List?;
      final lines = <String>[
        if (message != null && message.isNotEmpty) message,
        if (content != null && content.isNotEmpty) content,
        if (conflicts != null && conflicts.isNotEmpty) ...[
          '相关既有条目：',
          for (final c in conflicts)
            if (c is Map)
              '- v${c['revision'] ?? 1} · ${_compact('${c['content'] ?? ''}', 120)}',
        ],
      ];
      return lines.isEmpty ? null : lines.join('\n');
    case 'search_history':
      final hits = decoded['hits'] as List?;
      if (hits == null) return null;
      if (hits.isEmpty) return '未在已授权的其他历史会话中找到匹配内容。';
      final lines = <String>[
        '在授权历史会话中找到 ${hits.length} 条相关片段：',
        for (final item in hits)
          if (item is Map)
            '- 「${item['conversationTitle'] ?? '未命名会话'}」${_roleLabel(item['role'] as String?)}：${item['snippet'] ?? ''}',
      ];
      return lines.join('\n');
    case 'read_conversation':
      final inner = _decodeReadConversationPayload(record.result);
      if (inner == null) {
        if (decoded['content'] case final String text) return text;
        return null;
      }
      final title = (inner['conversationTitle'] as String?) ?? '历史会话';
      final messages = inner['messages'] as List? ?? const [];
      final lines = <String>[
        '会话「$title」（显示 ${messages.length} 条消息）',
        for (final m in messages)
          if (m is Map)
            '${_roleLabel(m['role'] as String?)}：${m['text'] ?? ''}',
      ];
      if (decoded['complete'] == false) lines.add('…（仍有后续内容可继续分页读取）');
      return lines.join('\n\n');
    default:
      return null;
  }
}

/// 记忆 CRUD 结构化面板（覆盖 `read_memory` / `write_memory` / `update_memory` / `delete_memory`）。
class ToolMemoryPanel extends StatelessWidget {
  const ToolMemoryPanel({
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
    final decoded = _decodeMap(record.result);
    final failed = record.status == ToolCallStatus.failed;
    if (failed) {
      return _MemoryErrorPanel(
        message:
            (decoded?['message'] as String?) ??
            (output.isNotEmpty ? output : '记忆操作失败'),
        conflicts: decoded?['conflicts'] is List
            ? (decoded!['conflicts'] as List)
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList()
            : const [],
        textKey: ValueKey('tool-result-${record.id}'),
      );
    }

    final isRunning =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared;
    if (isRunning && runningPlaceholder != null) {
      return runningPlaceholder!;
    }

    final args = record.arguments;
    final tags = <String>[];
    final scopeRaw =
        (decoded?['scope'] as String?) ?? (args['scope'] as String?);
    if (scopeRaw != null && scopeRaw.isNotEmpty) {
      tags.add(memoryScopeDisplayLabel(scopeRaw));
    }
    final catRaw =
        (decoded?['category'] as String?) ?? (args['category'] as String?);
    if (catRaw != null && catRaw.isNotEmpty) {
      tags.add(memoryCategoryDisplayLabel(catRaw));
    }
    final rev = decoded?['revision'] ?? args['expectedRevision'];
    if (rev is num) tags.add('版本 v${rev.toInt()}');
    if (decoded?['pinned'] == true || args['pinned'] == true) {
      tags.add('已置顶');
    }
    if (decoded?['suppressed'] == true || args['suppress'] == true) {
      tags.add('记录遗忘抑制');
    }
    if (record.toolName == 'update_memory' && args['enabled'] == false) {
      tags.add('停用条目');
    }
    if (record.toolName == 'write_memory' && args['mode'] == 'replace') {
      tags.add('替换既有条目');
    } else if (record.toolName == 'write_memory' && args['mode'] == 'merge') {
      tags.add('合并条目');
    }

    if (record.toolName == 'read_memory') {
      final query = (args['query'] as String?)?.trim() ?? '';
      final parsedEntries = _parseReadMemoryEntries(record.result ?? '');
      return _PanelFrame(
        tags: [
          if (query.isNotEmpty) '关键词「$query」' else '近期记忆',
          ...tags,
          if (parsedEntries.isNotEmpty) '命中 ${parsedEntries.length} 条',
        ],
        onCopy: output.isNotEmpty && onCopy != null
            ? () => onCopy!(output, '复制记忆内容')
            : null,
        child: parsedEntries.isEmpty
            ? Text(
                output.isEmpty ? '没有匹配的已启用记忆。' : output,
                key: ValueKey('tool-result-${record.id}'),
                style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
              )
            : Column(
                key: ValueKey('tool-result-${record.id}'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < parsedEntries.length; i++) ...[
                    if (i > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: QiaoyueDashedDivider(),
                      ),
                    _ReadMemoryEntryTile(entry: parsedEntries[i]),
                  ],
                ],
              ),
      );
    }

    final bodyText = (args['content'] as String?)?.trim().isNotEmpty == true
        ? (args['content'] as String).trim()
        : (decoded?['content'] as String?)?.trim().isNotEmpty == true
        ? (decoded!['content'] as String).trim()
        : (decoded?['message'] as String?)?.trim().isNotEmpty == true
        ? (decoded!['message'] as String).trim()
        : (record.toolName == 'delete_memory'
              ? (args['suppress'] == true
                    ? '删除该长期记忆，并建立遗忘抑制记录以防止自动整理重新提取。'
                    : '删除该长期记忆，并同步失效关联摘要与检索索引。')
              : output);

    final statusNote = record.status == ToolCallStatus.succeeded
        ? (decoded?['message'] as String?)
        : null;

    return _PanelFrame(
      tags: tags,
      onCopy: bodyText.isNotEmpty && onCopy != null
          ? () => onCopy!(bodyText, '复制记忆内容')
          : null,
      child: Column(
        key: ValueKey('tool-result-${record.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (statusNote != null &&
              statusNote.isNotEmpty &&
              statusNote != bodyText) ...[
            Text(
              statusNote,
              style: TextStyle(
                fontSize: 12,
                height: 17 / 12,
                fontWeight: FontWeight.w500,
                color: qy.ink2,
              ),
            ),
            const SizedBox(height: 6),
          ],
          SelectionArea(
            child: Text(
              bodyText.isEmpty ? '（无内容）' : bodyText,
              style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
            ),
          ),
          if (args['suppressionTopic'] case final String topic
              when topic.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '抑制主题：${topic.trim()}',
              style: TextStyle(fontSize: 12, color: qy.ink3),
            ),
          ],
        ],
      ),
    );
  }
}

/// 跨会话历史检索与有界回读面板（`search_history` / `read_conversation`）。
class ToolCrossConversationPanel extends StatelessWidget {
  const ToolCrossConversationPanel({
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
    if (failed) {
      return _MemoryErrorPanel(
        message: output.isNotEmpty ? output : '历史会话访问失败',
        textKey: ValueKey('tool-result-${record.id}'),
      );
    }
    final isRunning =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared;
    if (isRunning && runningPlaceholder != null) {
      return runningPlaceholder!;
    }

    if (record.toolName == 'search_history') {
      final decoded = _decodeMap(record.result);
      final query =
          (decoded?['query'] as String?) ??
          (record.arguments['query'] as String?) ??
          '';
      final hits = (decoded?['hits'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      final lookback = decoded?['lookbackDays'];
      return _PanelFrame(
        tags: [
          if (query.isNotEmpty) '搜索「$query」',
          '命中 ${hits.length} 条',
          if (lookback is num) '近 ${lookback.toInt()} 天',
        ],
        onCopy: output.isNotEmpty && onCopy != null
            ? () => onCopy!(output, '复制检索结果')
            : null,
        child: hits.isEmpty
            ? Text(
                '未在已授权的其他历史会话中找到匹配片段。',
                key: ValueKey('tool-result-${record.id}'),
                style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
              )
            : Column(
                key: ValueKey('tool-result-${record.id}'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < hits.length; i++) ...[
                    if (i > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: QiaoyueDashedDivider(),
                      ),
                    _SearchHistoryHitTile(hit: hits[i]),
                  ],
                ],
              ),
      );
    }

    // read_conversation
    final envelope = _decodeMap(record.result);
    final inner = _decodeReadConversationPayload(record.result);
    final title = (inner?['conversationTitle'] as String?) ?? '历史会话';
    final messages = (inner?['messages'] as List? ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    final complete = envelope?['complete'] != false;
    return _PanelFrame(
      tags: [title, '${messages.length} 条消息', if (!complete) '仍有后续分页'],
      onCopy: output.isNotEmpty && onCopy != null
          ? () => onCopy!(output, '复制回读片段')
          : null,
      child: messages.isEmpty
          ? Text(
              output.isEmpty ? '该会话片段暂无可展示消息。' : output,
              key: ValueKey('tool-result-${record.id}'),
              style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink2),
            )
          : Column(
              key: ValueKey('tool-result-${record.id}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < messages.length; i++) ...[
                  if (i > 0)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: QiaoyueDashedDivider(),
                    ),
                  _ConversationMessageTile(message: messages[i]),
                ],
              ],
            ),
    );
  }
}

class _PanelFrame extends StatelessWidget {
  const _PanelFrame({required this.tags, required this.child, this.onCopy});

  final List<String> tags;
  final Widget child;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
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
          if (tags.isNotEmpty || onCopy != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final tag in tags)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: qy.tag,
                              borderRadius: AppRadius.tagAll,
                            ),
                            child: Text(
                              tag,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 16 / 11.5,
                                fontWeight: FontWeight.w500,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (onCopy != null)
                    IconButton(
                      tooltip: '复制内容',
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      padding: EdgeInsets.zero,
                      icon: QiaoyueIcon(
                        QiaoyueIcons.copy,
                        size: 14,
                        color: qy.ink3,
                      ),
                      onPressed: onCopy,
                    ),
                ],
              ),
            ),
          ToolPanelScrollBox(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
            child: child,
          ),
        ],
      ),
    );
  }
}

class _MemoryErrorPanel extends StatelessWidget {
  const _MemoryErrorPanel({
    required this.message,
    this.conflicts = const [],
    this.textKey,
  });

  final String message;
  final List<Map<String, dynamic>> conflicts;
  final Key? textKey;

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
        defaultMaxHeight: 220,
        previewMaxHeight: 108,
        pinnedMaxHeight: 340,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: QiaoyueIcon(
                    QiaoyueIcons.error,
                    size: 15,
                    color: qy.err,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message,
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
            if (conflicts.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final item in conflicts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '· v${item['revision'] ?? 1}：${_compact('${item['content'] ?? ''}', 96)}',
                    style: TextStyle(
                      fontSize: 12,
                      height: 17 / 12,
                      color: qy.ink2,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ParsedMemoryLine {
  const _ParsedMemoryLine({required this.meta, required this.body});
  final String meta;
  final String body;
}

class _ReadMemoryEntryTile extends StatelessWidget {
  const _ReadMemoryEntryTile({required this.entry});
  final _ParsedMemoryLine entry;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entry.meta,
          style: TextStyle(fontSize: 11.5, height: 16 / 11.5, color: qy.ink3),
        ),
        const SizedBox(height: 3),
        SelectionArea(
          child: Text(
            entry.body,
            style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
          ),
        ),
      ],
    );
  }
}

class _SearchHistoryHitTile extends StatelessWidget {
  const _SearchHistoryHitTile({required this.hit});
  final Map<String, dynamic> hit;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final title = (hit['conversationTitle'] as String?)?.trim();
    final role = _roleLabel(hit['role'] as String?);
    final time = _formatIsoShort(hit['createdAt'] as String?);
    final snippet = (hit['snippet'] as String?) ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title == null || title.isEmpty ? '未命名会话' : title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 18 / 12.5,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
            if (time.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                '$role · $time',
                style: TextStyle(
                  fontSize: 11.5,
                  color: qy.ink3,
                  fontFeatures: QiaoyueTypography.tabularFeatures,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 3),
        SelectionArea(
          child: Text(
            snippet,
            style: TextStyle(fontSize: 12.5, height: 19 / 12.5, color: qy.ink2),
          ),
        ),
      ],
    );
  }
}

class _ConversationMessageTile extends StatelessWidget {
  const _ConversationMessageTile({required this.message});
  final Map<String, dynamic> message;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final role = _roleLabel(message['role'] as String?);
    final time = _formatIsoShort(message['createdAt'] as String?);
    final text = (message['text'] as String?) ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          time.isEmpty ? role : '$role · $time',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: qy.ink3,
          ),
        ),
        const SizedBox(height: 3),
        SelectionArea(
          child: Text(
            text,
            style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
          ),
        ),
      ],
    );
  }
}

List<_ParsedMemoryLine> _parseReadMemoryEntries(String raw) {
  final decoded = _decodeMap(raw);
  if (decoded != null) {
    final list = decoded['memories'] as List? ?? decoded['items'] as List?;
    if (list != null) {
      final entries = <_ParsedMemoryLine>[];
      for (final item in list) {
        if (item is! Map) continue;
        final scope = memoryScopeDisplayLabel(
          (item['scopeType'] ?? item['scope']) as String?,
        );
        final cat = item['category'] is String
            ? memoryCategoryDisplayLabel(item['category'] as String)
            : '';
        final rev = item['revision'];
        final metaParts = <String>[
          scope,
          if (cat.isNotEmpty) cat,
          if (rev is num) 'v${rev.toInt()}',
          if (item['pinned'] == true) '置顶',
        ];
        final body = (item['content'] as String?)?.trim() ?? '';
        if (body.isNotEmpty) {
          entries.add(
            _ParsedMemoryLine(meta: metaParts.join(' · '), body: body),
          );
        }
      }
      return entries;
    }
  }
  if (!raw.contains('[记忆 ')) return const [];
  final regex = RegExp(r'\[记忆 [^\]]+\]\n');
  final matches = regex.allMatches(raw).toList();
  if (matches.isEmpty) return const [];
  final entries = <_ParsedMemoryLine>[];
  for (var i = 0; i < matches.length; i++) {
    final header = raw.substring(matches[i].start + 1, matches[i].end - 2);
    final bodyStart = matches[i].end;
    final bodyEnd = i + 1 < matches.length ? matches[i + 1].start : raw.length;
    final body = raw.substring(bodyStart, bodyEnd).trim();
    final parts = header.split('；');
    final displayMeta = parts
        .where((p) => !p.startsWith('运行 '))
        .map((p) => p.replaceFirst(RegExp(r'^记忆 \S+\s*'), ''))
        .where((p) => p.trim().isNotEmpty)
        .join(' · ');
    entries.add(
      _ParsedMemoryLine(
        meta: displayMeta.isEmpty ? '长期记忆' : displayMeta,
        body: body,
      ),
    );
  }
  return entries;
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

Map<String, dynamic>? _decodeReadConversationPayload(String? raw) {
  final envelope = _decodeMap(raw);
  if (envelope == null) return null;
  final innerRaw = envelope['content'];
  if (innerRaw is String) return _decodeMap(innerRaw);
  if (envelope['messages'] is List) return envelope;
  return null;
}

String _roleLabel(String? role) => switch (role) {
  'user' => '用户',
  'assistant' => '助手',
  'system' => '系统',
  _ => '消息',
};

String _formatIsoShort(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final dt = DateTime.tryParse(iso)?.toLocal();
  if (dt == null) return '';
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '$m-$d $hh:$mm';
}

String _compact(String text, int maxRunes) {
  final single = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final runes = single.runes.toList();
  if (runes.length <= maxRunes) return single;
  return '${String.fromCharCodes(runes.take(maxRunes))}…';
}
