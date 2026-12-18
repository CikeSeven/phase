import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/memory_entry.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/repositories/memory_repository.dart';
import 'memory_history_redaction.dart';
import 'tool_panel_scroll_box.dart';

export 'memory_history_redaction.dart';

/// 记忆与跨会话历史工具的统一展示辅助与巧月结构化面板。
///
/// 职责边界：
/// - 输入：`read_memory` / `write_memory` / `update_memory` / `delete_memory` /
///   `search_history` / `read_conversation` 的 [ToolCallRecord]；
/// - 输出：纯中文单行摘要、纯文本回执拆包与结构化巧月卡片/确认底板视图（无原始 JSON 倾倒）；
/// - 副作用：仅通过 [onCopy] 回调触发复制。

String? _asString(Object? value) => value is String ? value : null;

String _asTrimmed(Object? value) => value is String ? value.trim() : '';

List<dynamic>? _asList(Object? value) => value is List ? value : null;

List<String> _asStringList(Object? value) => value is List
    ? [
        for (final item in value)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ]
    : const [];

int? _asInt(Object? value) => value is num ? value.toInt() : null;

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
      final query = redactMemoryHistoryText(_asTrimmed(args['query']));
      final catRaw = _asString(args['category']);
      final cat = catRaw != null ? memoryCategoryDisplayLabel(catRaw) : '';
      if (query.isNotEmpty) return '「$query」${cat.isEmpty ? '' : ' · $cat'}';
      return cat.isEmpty ? '全部有效记忆' : cat;
    case 'write_memory':
      final scope = memoryScopeDisplayLabel(_asString(args['scope']));
      final mode = _asString(args['mode']);
      final targetId = _asTrimmed(args['targetId']);
      final content = redactMemoryHistoryText(_asTrimmed(args['content']));
      if ((mode == 'replace' || mode == 'merge') && targetId.isNotEmpty) {
        final verb = mode == 'replace' ? '替换' : '合并';
        return content.isEmpty
            ? '$verb $targetId'
            : '$verb $targetId · ${_compact(content, 36)}';
      }
      return content.isEmpty ? scope : '$scope · ${_compact(content, 44)}';
    case 'update_memory':
      final id = _asTrimmed(args['id']);
      final content = redactMemoryHistoryText(_asTrimmed(args['content']));
      final mergeIds = _asStringList(args['mergeIds']);
      if (mergeIds.isNotEmpty) {
        return id.isEmpty
            ? '合并 ${mergeIds.length + 1} 条记忆'
            : '合并 ${mergeIds.length + 1} 条记忆到 $id';
      }
      if (args['enabled'] == false) return id.isEmpty ? '停用记忆' : '停用记忆 $id';
      if (args['enabled'] == true && content.isEmpty) {
        return id.isEmpty ? '启用记忆' : '启用记忆 $id';
      }
      if (args['pinned'] == true && content.isEmpty) {
        return id.isEmpty ? '置顶记忆' : '置顶记忆 $id';
      }
      if (args['pinned'] == false && content.isEmpty) {
        return id.isEmpty ? '取消置顶' : '取消置顶 $id';
      }
      final rawExpires = _asString(args['expiresAt']);
      if (content.isEmpty &&
          (args['clearExpiresAt'] == true ||
              (rawExpires != null && rawExpires.trim().isEmpty))) {
        return id.isEmpty ? '取消有效期（长期有效）' : '$id · 取消有效期';
      }
      if (content.isEmpty &&
          rawExpires != null &&
          rawExpires.trim().isNotEmpty) {
        final expiry = _formatExpiryDisplay(rawExpires);
        return id.isEmpty ? '有效期至 $expiry' : '$id · 有效期至 $expiry';
      }
      if (content.isEmpty) return id.isEmpty ? '更新记忆' : '更新记忆 $id';
      return id.isEmpty
          ? _compact(content, 44)
          : '$id · ${_compact(content, 36)}';
    case 'delete_memory':
      final id = _asTrimmed(args['id']);
      if (id.isNotEmpty) {
        return args['suppress'] == true ? '删除 $id · 遗忘抑制' : '删除记忆 $id';
      }
      return args['suppress'] == true ? '删除并记录遗忘抑制' : '删除指定记忆';
    case 'search_history':
      final query = redactMemoryHistoryText(_asTrimmed(args['query']));
      return query.isEmpty ? null : '「$query」';
    case 'read_conversation':
      final decoded = _decodeReadConversationPayload(record.result);
      final title = redactMemoryHistoryText(
        _asTrimmed(decoded?['conversationTitle']),
      );
      if (title.isNotEmpty) return title;
      return '回读授权历史会话';
    default:
      return null;
  }
}

/// 将 6 个记忆/跨会话工具的结构化回执转为脱敏自然中文文本（供复制与兜底纯文本展示）。
String? presentMemoryHistoryToolOutput(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  switch (record.toolName) {
    case 'read_memory':
      final list = _asList(decoded['memories']) ?? _asList(decoded['items']);
      if (list == null) return null;
      if (list.isEmpty) return '没有匹配的已启用记忆。';
      final lines = <String>[
        '匹配的记忆（共 ${list.length} 条）：',
        for (final item in list)
          if (item is Map)
            '- [${memoryScopeDisplayLabel(_asString(item['scopeType'] ?? item['scope']))}] ${redactMemoryHistoryText(_asString(item['content']) ?? '')}',
      ];
      return lines.join('\n');
    case 'write_memory' || 'update_memory' || 'delete_memory':
      final message = _asString(decoded['message']);
      final content = _asString(decoded['content']);
      final conflicts = _asList(decoded['conflicts']);
      final lines = <String>[
        if (message != null && message.isNotEmpty)
          redactMemoryHistoryText(message),
        if (content != null && content.isNotEmpty)
          redactMemoryHistoryText(content),
        if (conflicts != null && conflicts.isNotEmpty) ...[
          '相关既有条目：',
          for (final c in conflicts)
            if (c is Map) _formatConflictLine(c),
        ],
      ];
      return lines.isEmpty ? null : lines.join('\n');
    case 'search_history':
      final hits = _asList(decoded['hits']);
      if (hits == null) return null;
      if (hits.isEmpty) return '未在已授权的其他历史会话中找到匹配内容。';
      final lines = <String>[
        '在授权历史会话中找到 ${hits.length} 条相关片段：',
        for (final item in hits)
          if (item is Map)
            '- 「${_asTrimmed(item['conversationTitle']).isEmpty ? '未命名会话' : redactMemoryHistoryText(_asTrimmed(item['conversationTitle']))}」${_roleLabel(_asString(item['role']))}：${redactMemoryHistoryText(_asString(item['snippet']) ?? '')}',
      ];
      return lines.join('\n');
    case 'read_conversation':
      final inner = _decodeReadConversationPayload(record.result);
      if (inner == null) {
        final text = _asString(decoded['content']);
        if (text != null && text.isNotEmpty) {
          return redactMemoryHistoryText(text);
        }
        return null;
      }
      final rawTitle = _asTrimmed(inner['conversationTitle']);
      final title = rawTitle.isEmpty
          ? '历史会话'
          : redactMemoryHistoryText(rawTitle);
      final messages = _asList(inner['messages']) ?? const [];
      final lines = <String>[
        '会话「$title」（显示 ${messages.length} 条消息）',
        for (final m in messages)
          if (m is Map)
            '${_roleLabel(_asString(m['role']))}：${redactMemoryHistoryText(_asString(m['text']) ?? '')}${m['truncated'] == true ? '…' : ''}',
      ];
      if (decoded['complete'] == false) lines.add('…（仍有后续内容可继续分页读取）');
      return lines.join('\n\n');
    default:
      return null;
  }
}

String _formatConflictLine(Map<dynamic, dynamic> item) {
  final rev = _asInt(item['revision']) ?? 1;
  final id = _asTrimmed(item['id']);
  final content = redactMemoryHistoryText(_asTrimmed(item['content']));
  if (content.isNotEmpty) {
    return '- ${id.isEmpty ? '' : '$id · '}v$rev · ${_compact(content, 120)}';
  }
  return '- ${id.isEmpty ? '既有条目' : id} · v$rev（当前读取范围未展示正文）';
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
    final safeOutput = redactMemoryHistoryText(output);
    final failed = record.status == ToolCallStatus.failed;
    if (failed) {
      final rawErr = _asString(decoded?['message']);
      return _MemoryErrorPanel(
        message: rawErr != null && rawErr.isNotEmpty
            ? redactMemoryHistoryText(rawErr)
            : (safeOutput.isNotEmpty ? safeOutput : '记忆操作失败'),
        conflicts: _asList(decoded?['conflicts']) != null
            ? _asList(decoded?['conflicts'])!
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
        _asString(decoded?['scope'] ?? decoded?['scopeType']) ??
        _asString(args['scope']);
    if (scopeRaw != null && scopeRaw.isNotEmpty) {
      tags.add(memoryScopeDisplayLabel(scopeRaw));
    }
    final catRaw =
        _asString(decoded?['category']) ?? _asString(args['category']);
    if (catRaw != null && catRaw.isNotEmpty) {
      tags.add(memoryCategoryDisplayLabel(catRaw));
    }
    final rev =
        _asInt(decoded?['revision']) ?? _asInt(args['expectedRevision']);
    if (rev != null) tags.add('版本 v$rev');
    if (decoded?['pinned'] == true || args['pinned'] == true) {
      tags.add('已置顶');
    }
    if (decoded?['suppressed'] == true || args['suppress'] == true) {
      tags.add('记录遗忘抑制');
    }
    if (record.toolName == 'update_memory' && args['enabled'] == false) {
      tags.add('停用条目');
    } else if (record.toolName == 'update_memory' && args['enabled'] == true) {
      tags.add('启用条目');
    }
    if (record.toolName == 'update_memory' && args['pinned'] == false) {
      tags.add('取消置顶');
    }
    final rawArgExpires = _asString(args['expiresAt']);
    final clearingExpiry =
        args['clearExpiresAt'] == true ||
        (rawArgExpires != null && rawArgExpires.trim().isEmpty);
    final resolvedExpiryRaw = clearingExpiry
        ? null
        : (_asString(decoded?['expiresAt']) ??
              (rawArgExpires != null && rawArgExpires.trim().isNotEmpty
                  ? rawArgExpires
                  : null));
    final formattedExpiry = _formatExpiryDisplay(resolvedExpiryRaw);
    if (clearingExpiry) {
      tags.add('取消有效期（长期有效）');
    } else if (formattedExpiry.isNotEmpty) {
      tags.add('有效期至 $formattedExpiry');
    }
    final writeMode = _asString(args['mode']);
    if (record.toolName == 'write_memory' && writeMode == 'replace') {
      tags.add('替换既有条目');
    } else if (record.toolName == 'write_memory' && writeMode == 'merge') {
      tags.add('合并条目');
    }

    if (record.toolName == 'read_memory') {
      final query = redactMemoryHistoryText(_asTrimmed(args['query']));
      final awaitingPreview =
          record.status == ToolCallStatus.awaitingConfirmation &&
          (record.result == null || record.result!.isEmpty);
      if (awaitingPreview) {
        final limit = _asInt(args['limit']);
        return _PanelFrame(
          tags: [
            if (query.isNotEmpty) '关键词「$query」' else '近期记忆',
            ...tags,
            if (limit != null) '最多 $limit 条',
          ],
          onCopy: query.isNotEmpty && onCopy != null
              ? () => onCopy!(query, '复制检索词')
              : null,
          child: Text(
            query.isNotEmpty
                ? '将在当前授权范围内检索与「$query」相关的长期记忆。'
                : '将在当前授权范围内读取近期有效长期记忆。',
            key: ValueKey('tool-result-${record.id}'),
            style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
          ),
        );
      }
      final parsedEntries = _parseReadMemoryEntries(record.result ?? '');
      final copyable = parsedEntries.isNotEmpty
          ? [for (final e in parsedEntries) '${e.meta}\n${e.body}'].join('\n\n')
          : safeOutput;
      return _PanelFrame(
        tags: [
          if (query.isNotEmpty) '关键词「$query」' else '近期记忆',
          ...tags,
          if (parsedEntries.isNotEmpty) '命中 ${parsedEntries.length} 条',
        ],
        onCopy: copyable.isNotEmpty && onCopy != null
            ? () => onCopy!(copyable, '复制记忆内容')
            : null,
        child: parsedEntries.isEmpty
            ? Text(
                safeOutput.isEmpty ? '没有匹配的已启用记忆。' : safeOutput,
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

    final targetId = switch (record.toolName) {
      'delete_memory' || 'update_memory' =>
        _asTrimmed(args['id']).isNotEmpty
            ? _asTrimmed(args['id'])
            : _asTrimmed(decoded?['id']),
      'write_memory' when writeMode == 'replace' || writeMode == 'merge' =>
        _asTrimmed(args['targetId']).isNotEmpty
            ? _asTrimmed(args['targetId'])
            : _asTrimmed(decoded?['id']),
      _ => '',
    };
    final mergeIds = _asStringList(args['mergeIds']);
    final showTargetPreview = targetId.isNotEmpty || mergeIds.isNotEmpty;

    final argContent = redactMemoryHistoryText(_asTrimmed(args['content']));
    final decodedContent = redactMemoryHistoryText(
      _asTrimmed(decoded?['content']),
    );
    final decodedMessage = redactMemoryHistoryText(
      _asTrimmed(decoded?['message']),
    );
    final updateMetaSummary = record.toolName == 'update_memory'
        ? _buildUpdateMetadataSummary(
            args,
            clearingExpiry: clearingExpiry,
            formattedExpiry: formattedExpiry,
          )
        : '';
    final bodyText = argContent.isNotEmpty
        ? argContent
        : decodedContent.isNotEmpty
        ? decodedContent
        : decodedMessage.isNotEmpty
        ? decodedMessage
        : (record.toolName == 'delete_memory'
              ? (args['suppress'] == true
                    ? '删除该长期记忆，并建立遗忘抑制记录以防止自动整理重新提取。'
                    : '删除该长期记忆，并同步失效关联摘要与检索索引。')
              : (updateMetaSummary.isNotEmpty
                    ? updateMetaSummary
                    : safeOutput));

    final rawStatusNote = record.status == ToolCallStatus.succeeded
        ? _asString(decoded?['message'])
        : null;
    final statusNote = rawStatusNote == null
        ? null
        : redactMemoryHistoryText(rawStatusNote);
    final suppressionTopic = redactMemoryHistoryText(
      _asTrimmed(args['suppressionTopic']),
    );

    return _PanelFrame(
      tags: tags,
      onCopy: bodyText.isNotEmpty && onCopy != null
          ? () => onCopy!(bodyText, '复制记忆内容')
          : null,
      child: Column(
        key: ValueKey('tool-result-${record.id}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTargetPreview) ...[
            _MemoryTargetPreview(
              targetId: targetId,
              mergeIds: mergeIds,
              lookupLiveSummary:
                  record.status == ToolCallStatus.awaitingConfirmation,
            ),
            const SizedBox(height: 8),
          ],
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
          if (suppressionTopic.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '抑制主题：$suppressionTopic',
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
    final safeOutput = redactMemoryHistoryText(output);
    final failed = record.status == ToolCallStatus.failed;
    if (failed) {
      return _MemoryErrorPanel(
        message: safeOutput.isNotEmpty ? safeOutput : '历史会话访问失败',
        textKey: ValueKey('tool-result-${record.id}'),
      );
    }
    final isRunning =
        record.status == ToolCallStatus.executing ||
        record.status == ToolCallStatus.prepared;
    if (isRunning && runningPlaceholder != null) {
      return runningPlaceholder!;
    }

    final awaitingPreview =
        record.status == ToolCallStatus.awaitingConfirmation &&
        (record.result == null || record.result!.isEmpty);
    final args = record.arguments;

    if (record.toolName == 'search_history') {
      if (awaitingPreview) {
        final query = redactMemoryHistoryText(_asTrimmed(args['query']));
        final limit = _asInt(args['limit']);
        final lookback = _asInt(args['lookbackDays']);
        return _PanelFrame(
          tags: [
            if (query.isNotEmpty) '搜索「$query」' else '跨会话检索',
            if (limit != null) '最多 $limit 条',
            if (lookback != null) '近 $lookback 天',
          ],
          onCopy: query.isNotEmpty && onCopy != null
              ? () => onCopy!(query, '复制搜索词')
              : null,
          child: Text(
            query.isNotEmpty
                ? '将在已授权的其他非临时历史会话中搜索「$query」。'
                : '将在已授权的其他非临时历史会话中执行检索。',
            key: ValueKey('tool-result-${record.id}'),
            style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
          ),
        );
      }

      final decoded = _decodeMap(record.result);
      final rawQuery = _asTrimmed(decoded?['query']).isNotEmpty
          ? _asTrimmed(decoded?['query'])
          : _asTrimmed(args['query']);
      final query = redactMemoryHistoryText(rawQuery);
      final hits = (_asList(decoded?['hits']) ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
      final lookback = _asInt(decoded?['lookbackDays']);
      return _PanelFrame(
        tags: [
          if (query.isNotEmpty) '搜索「$query」',
          '命中 ${hits.length} 条',
          if (lookback != null) '近 $lookback 天',
        ],
        onCopy: safeOutput.isNotEmpty && onCopy != null
            ? () => onCopy!(safeOutput, '复制检索结果')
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
    if (awaitingPreview) {
      final targetConvId = _asTrimmed(args['conversationId']);
      final anchorMsgId = _asTrimmed(args['messageId']);
      final window = _asInt(args['window']);
      final direction = _asTrimmed(args['direction']);
      final directionLabel = switch (direction) {
        'before' => '向前翻页',
        'after' => '向后翻页',
        'around' => '锚点上下文',
        _ => '',
      };
      final maxBytes = _asInt(args['maxBytes']);
      final hasCursor = _asTrimmed(args['cursor']).isNotEmpty;
      return _PanelFrame(
        tags: [
          '回读历史会话',
          if (directionLabel.isNotEmpty) directionLabel,
          if (window != null) '窗口 $window 条',
          if (hasCursor) '继续分页',
          if (maxBytes != null) '上限 $maxBytes 字节',
        ],
        child: Column(
          key: ValueKey('tool-result-${record.id}'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (targetConvId.isNotEmpty || anchorMsgId.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: qy.surface,
                  borderRadius: AppRadius.tagAll,
                  border: Border.all(color: qy.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (targetConvId.isNotEmpty)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '目标会话',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 17 / 11.5,
                              fontWeight: FontWeight.w500,
                              color: qy.ink3,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              targetConvId,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: QiaoyueTypography.mono(
                                fontSize: 11.5,
                                height: 17,
                                color: qy.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (anchorMsgId.isNotEmpty) ...[
                      if (targetConvId.isNotEmpty) const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '锚点消息',
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 17 / 11.5,
                              fontWeight: FontWeight.w500,
                              color: qy.ink3,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              anchorMsgId,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: QiaoyueTypography.mono(
                                fontSize: 11.5,
                                height: 17,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
            Text(
              '将在当前跨会话授权范围内分页读取该历史会话片段。',
              style: TextStyle(fontSize: 13, height: 20 / 13, color: qy.ink),
            ),
          ],
        ),
      );
    }

    final envelope = _decodeMap(record.result);
    final inner = _decodeReadConversationPayload(record.result);
    final rawTitle = _asTrimmed(inner?['conversationTitle']);
    final title = rawTitle.isEmpty ? '历史会话' : redactMemoryHistoryText(rawTitle);
    final messages = (_asList(inner?['messages']) ?? const [])
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
    final complete = envelope?['complete'] != false;
    final hasEarlier = inner?['hasEarlier'] == true;
    final hasLater = inner?['hasLater'] == true;
    return _PanelFrame(
      tags: [
        title,
        '${messages.length} 条消息',
        if (hasEarlier) '有更早消息',
        if (hasLater || !complete) '有后续消息',
      ],
      onCopy: safeOutput.isNotEmpty && onCopy != null
          ? () => onCopy!(safeOutput, '复制回读片段')
          : null,
      child: messages.isEmpty
          ? Text(
              safeOutput.isEmpty ? '该会话片段暂无可展示消息。' : safeOutput,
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
                    _formatConflictLine(item).replaceFirst('- ', '· '),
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

class _MemoryTargetPreview extends StatefulWidget {
  const _MemoryTargetPreview({
    required this.targetId,
    required this.mergeIds,
    required this.lookupLiveSummary,
  });

  final String targetId;
  final List<String> mergeIds;
  final bool lookupLiveSummary;

  @override
  State<_MemoryTargetPreview> createState() => _MemoryTargetPreviewState();
}

class _MemoryTargetPreviewState extends State<_MemoryTargetPreview> {
  String? _targetExcerpt;

  @override
  void initState() {
    super.initState();
    if (widget.lookupLiveSummary && widget.targetId.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_loadExcerpt());
      });
    }
  }

  @override
  void didUpdateWidget(covariant _MemoryTargetPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.targetId != oldWidget.targetId ||
        widget.lookupLiveSummary != oldWidget.lookupLiveSummary) {
      _targetExcerpt = null;
      if (widget.lookupLiveSummary && widget.targetId.isNotEmpty) {
        unawaited(_loadExcerpt());
      }
    }
  }

  Future<void> _loadExcerpt() async {
    ProviderContainer? container;
    try {
      container = ProviderScope.containerOf(context, listen: false);
    } catch (_) {
      return;
    }
    try {
      final repo = await container.read(memoryRepositoryProvider.future);
      final entry = await repo.getById(widget.targetId);
      if (!mounted || entry == null) return;
      final redacted = redactMemoryHistoryText(entry.content);
      if (redacted.isEmpty) return;
      setState(() {
        _targetExcerpt = _compact(redacted, 96);
      });
    } catch (_) {
      // 独立卡片测试或数据库未初始化时仅展示目标引用，不阻断确认流。
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.tagAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.targetId.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '目标条目',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 17 / 11.5,
                    fontWeight: FontWeight.w500,
                    color: qy.ink3,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.targetId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
          if (widget.mergeIds.isNotEmpty) ...[
            if (widget.targetId.isNotEmpty) const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '合并条目',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 17 / 11.5,
                    fontWeight: FontWeight.w500,
                    color: qy.ink3,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.mergeIds.join('、'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 17,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (_targetExcerpt != null) ...[
            const SizedBox(height: 4),
            Text(
              '现有内容：$_targetExcerpt',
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

String _buildUpdateMetadataSummary(
  Map<String, dynamic> args, {
  required bool clearingExpiry,
  required String formattedExpiry,
}) {
  final changes = <String>[
    if (args['enabled'] == false) '停用该长期记忆条目',
    if (args['enabled'] == true) '重新启用该长期记忆条目',
    if (args['pinned'] == true) '置顶该长期记忆条目',
    if (args['pinned'] == false) '取消置顶该长期记忆条目',
    if (_asString(args['category']) case final String cat when cat.isNotEmpty)
      '将分类调整为「${memoryCategoryDisplayLabel(cat)}」',
    if (clearingExpiry) '取消有效期（改为长期有效）',
    if (!clearingExpiry && formattedExpiry.isNotEmpty)
      '将有效期调整为 $formattedExpiry',
  ];
  if (changes.isEmpty) return '';
  return '${changes.join('；')}。';
}

String _formatExpiryDisplay(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  final dt = DateTime.tryParse(raw.trim())?.toLocal();
  if (dt == null) return redactMemoryHistoryText(raw.trim());
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '$y-$m-$d $hh:$mm';
}

class _SearchHistoryHitTile extends StatelessWidget {
  const _SearchHistoryHitTile({required this.hit});
  final Map<String, dynamic> hit;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final rawTitle = _asTrimmed(hit['conversationTitle']);
    final title = rawTitle.isEmpty ? '' : redactMemoryHistoryText(rawTitle);
    final role = _roleLabel(_asString(hit['role']));
    final time = _formatIsoShort(_asString(hit['createdAt']));
    final snippet = redactMemoryHistoryText(_asString(hit['snippet']) ?? '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title.isEmpty ? '未命名会话' : title,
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
    final role = _roleLabel(_asString(message['role']));
    final time = _formatIsoShort(_asString(message['createdAt']));
    final text = redactMemoryHistoryText(_asString(message['text']) ?? '');
    final continued = message['continued'] == true;
    final truncated = message['truncated'] == true;
    final metaParts = <String>[
      role,
      if (time.isNotEmpty) time,
      if (continued) '续前页',
      if (truncated) '本条截断',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          metaParts.join(' · '),
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: qy.ink3,
          ),
        ),
        const SizedBox(height: 3),
        SelectionArea(
          child: Text(
            truncated ? '$text…' : text,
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
    final list = _asList(decoded['memories']) ?? _asList(decoded['items']);
    if (list != null) {
      final entries = <_ParsedMemoryLine>[];
      for (final item in list) {
        if (item is! Map) continue;
        final scope = memoryScopeDisplayLabel(
          _asString(item['scopeType'] ?? item['scope']),
        );
        final catRaw = _asString(item['category']);
        final cat = catRaw != null ? memoryCategoryDisplayLabel(catRaw) : '';
        final rev = _asInt(item['revision']);
        final metaParts = <String>[
          scope,
          if (cat.isNotEmpty) cat,
          if (rev != null) 'v$rev',
          if (item['pinned'] == true) '置顶',
        ];
        final body = redactMemoryHistoryText(_asTrimmed(item['content']));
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
    final body = redactMemoryHistoryText(
      raw.substring(bodyStart, bodyEnd).trim(),
    );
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
  if (envelope['messages'] is List) return envelope;
  final innerRaw = envelope['content'];
  if (innerRaw is String) return _decodeMap(innerRaw);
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
