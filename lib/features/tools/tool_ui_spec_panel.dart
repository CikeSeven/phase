import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/tool_call_record.dart';
import 'tool_code_view.dart';
import 'tool_panel_scroll_box.dart';
import 'tool_presentation.dart';

/// `read_ui_spec` 的语义展示投影与巧月展开面板。
///
/// 输入：单条 `read_ui_spec` [ToolCallRecord]、已解包纯文本回执与运行态占位组件。
/// 输出：收起行副标题/右侧摘要、纯文本回执解包与巧月圆角 `10` 结构化面板。
/// 副作用：无（复制通过外部 [onCopy] 回调执行）。

/// 将 `read_ui_spec` 的英文主题键投影为中文短标牌。
String uiSpecTopicLabel(String? topic) => switch (topic?.trim().toLowerCase()) {
  'canvas' || 'math' || 'draw' => '矢量画布',
  'composite' || 'extended' => '扩展组件',
  'data' || 'binding' || 'table' => '数据绑定',
  'actions' || 'tool' || 'toolcall' => '交互动作',
  'core' => '基础组件',
  _ => '完整目录',
};

/// `read_ui_spec` 收起行单行目标（始终为中文主题名，避免暴露英文枚举键）。
String uiSpecToolDetail(ToolCallRecord record) {
  final decoded = _tryDecodeMap(record.result);
  final topic =
      (decoded?['topic'] as String?) ?? (record.arguments['topic'] as String?);
  return uiSpecTopicLabel(topic);
}

/// `read_ui_spec` 收起行右侧已完成摘要。
String? uiSpecToolRightSummary(ToolCallRecord record) {
  if (record.toolName != 'read_ui_spec') return null;
  final decoded = _tryDecodeMap(record.result);
  if (decoded == null) return null;
  final topic = (decoded['topic'] as String?)?.trim().toLowerCase();
  if (decoded['components'] case final List comps when comps.isNotEmpty) {
    return topic == 'canvas' ? '${comps.length} 个图元' : '${comps.length} 项组件';
  }
  if (decoded['kinds'] case final List kinds when kinds.isNotEmpty) {
    return '${kinds.length} 种动作';
  }
  if (decoded['tableAttrs'] is List || decoded['chartAttrs'] is List) {
    return '表格 · 图表';
  }
  final total =
      _listLength(decoded['coreComponents']) +
      _listLength(decoded['compositeComponents']) +
      _listLength(decoded['canvasPrimitives']);
  if (total > 0) return '$total 项组件';
  return null;
}

/// 将 `read_ui_spec` 的 JSON 回执解包为可读中文纯文本（用于复制与纯文本回落）。
String? presentUiSpecToolOutput(
  ToolCallRecord record,
  Map<String, dynamic> decoded,
) {
  if (decoded['error'] case final String error when error.trim().isNotEmpty) {
    return error.trim();
  }
  final view = UiSpecViewData.fromDecoded(record, decoded);
  final lines = <String>['主题：${view.topicLabel}'];
  for (final item in view.components) {
    final attrText = item.attrs.isEmpty ? '' : '（${item.attrs.join('、')}）';
    final summaryText = item.summary.isEmpty ? '' : '：${item.summary}';
    lines.add('• ${item.name}$summaryText$attrText');
  }
  for (final group in view.componentGroups) {
    if (group.items.isEmpty) continue;
    lines.add('${group.label}：${group.items.join('、')}');
  }
  if (view.helpers.isNotEmpty) {
    lines.add('辅助函数：${view.helpers.join('；')}');
  }
  for (final note in view.notes) {
    lines.add('${note.label}：${note.text}');
  }
  if (view.exampleCode case final String example when example.isNotEmpty) {
    lines.add('示例：\n$example');
  }
  return lines.join('\n');
}

class UiSpecComponentItem {
  const UiSpecComponentItem({
    required this.name,
    required this.summary,
    required this.attrs,
  });

  final String name;
  final String summary;
  final List<String> attrs;
}

class UiSpecViewData {
  const UiSpecViewData({
    required this.topicLabel,
    required this.hasResult,
    this.components = const [],
    this.componentGroups = const [],
    this.helpers = const [],
    this.notes = const [],
    this.exampleCode,
    this.errorMessage,
  });

  final String topicLabel;
  final bool hasResult;
  final List<UiSpecComponentItem> components;
  final List<({String label, List<String> items})> componentGroups;
  final List<String> helpers;
  final List<({String label, String text})> notes;
  final String? exampleCode;
  final String? errorMessage;

  static UiSpecViewData fromRecord(ToolCallRecord record) {
    final decoded = _tryDecodeMap(record.result);
    if (decoded == null) {
      return UiSpecViewData(
        topicLabel: uiSpecTopicLabel(record.arguments['topic'] as String?),
        hasResult: false,
      );
    }
    return fromDecoded(record, decoded);
  }

  static UiSpecViewData fromDecoded(
    ToolCallRecord record,
    Map<String, dynamic> decoded,
  ) {
    final topic =
        (decoded['topic'] as String?) ?? (record.arguments['topic'] as String?);
    final error = (decoded['error'] as String?)?.trim();
    final components = <UiSpecComponentItem>[];
    if (decoded['components'] case final List rawList) {
      for (final item in rawList) {
        if (item is Map) {
          final name = item['name']?.toString().trim() ?? '';
          if (name.isEmpty) continue;
          final summary = item['summary']?.toString().trim() ?? '';
          final attrs = item['attrs'] is List
              ? (item['attrs'] as List)
                    .map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList()
              : const <String>[];
          components.add(
            UiSpecComponentItem(name: name, summary: summary, attrs: attrs),
          );
        }
      }
    }

    final groups = <({String label, List<String> items})>[];
    void addGroup(String label, Object? raw) {
      if (raw is! List) return;
      final list = raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (list.isNotEmpty) groups.add((label: label, items: list));
    }

    addGroup('基础组件', decoded['coreComponents']);
    addGroup('扩展组件', decoded['compositeComponents']);
    addGroup('画布图元', decoded['canvasPrimitives']);
    addGroup('表格属性', decoded['tableAttrs']);
    addGroup('图表属性', decoded['chartAttrs']);
    addGroup('动作类型', decoded['kinds']);

    final helpers = decoded['helpers'] is List
        ? (decoded['helpers'] as List)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList()
        : const <String>[];

    final notes = <({String label, String text})>[];
    void addNote(String label, Object? raw) {
      final text = raw?.toString().trim() ?? '';
      if (text.isNotEmpty) notes.add((label: label, text: text));
    }

    addNote('数据声明', decoded['declaration']);
    addNote('色彩令牌', decoded['colors']);
    addNote('版本演进', decoded['versioning']);

    final example =
        ((decoded['example'] ?? decoded['toolCallExample']) as String?)?.trim();

    return UiSpecViewData(
      topicLabel: uiSpecTopicLabel(topic),
      hasResult: true,
      components: components,
      componentGroups: groups,
      helpers: helpers,
      notes: notes,
      exampleCode: (example != null && example.isNotEmpty) ? example : null,
      errorMessage: (error != null && error.isNotEmpty) ? error : null,
    );
  }
}

/// `read_ui_spec` 巧月结构化展开面板：完整覆盖待确认预览、运行态占位、完成态结构化目录与失败诊断。
class ToolReadUiSpecPanel extends StatelessWidget {
  const ToolReadUiSpecPanel({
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
    final view = UiSpecViewData.fromRecord(record);

    if (record.status == ToolCallStatus.failed) {
      final message =
          view.errorMessage ?? (output.trim().isEmpty ? '读取界面规范失败' : output);
      return _UiSpecErrorBanner(recordId: record.id, message: message);
    }

    if (record.status == ToolCallStatus.awaitingConfirmation) {
      final description = (record.arguments['description'] as String?)?.trim();
      return Container(
        decoration: BoxDecoration(
          color: qy.code,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.line),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.widget, size: 14, color: qy.ink2),
                const SizedBox(width: 8),
                Text('规范主题', style: TextStyle(fontSize: 12, color: qy.ink2)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    view.topicLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
            if (description != null && description.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                description,
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
              ),
            ],
          ],
        ),
      );
    }

    if (!view.hasResult) {
      if (ToolPresentation.isInFlight(record.status) &&
          runningPlaceholder != null) {
        return runningPlaceholder!;
      }
      return _UiSpecErrorBanner(
        recordId: record.id,
        message: output.trim().isEmpty ? '（无内容）' : output,
        isError: false,
      );
    }

    final summaryBadge = uiSpecToolRightSummary(record);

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
            padding: onCopy != null
                ? const EdgeInsets.fromLTRB(12, 2, 4, 2)
                : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.widget, size: 14, color: qy.ink2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    view.topicLabel,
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
                if (summaryBadge != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    summaryBadge,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                ],
                if (onCopy != null)
                  IconButton(
                    tooltip: '复制规范',
                    onPressed: () => onCopy!(
                      output.isNotEmpty ? output : view.topicLabel,
                      '复制规范',
                    ),
                    icon: QiaoyueIcon(
                      QiaoyueIcons.copy,
                      size: 14,
                      color: qy.ink2,
                    ),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ToolPanelScrollBox(
            defaultMaxHeight: 240,
            previewMaxHeight: 108,
            pinnedMaxHeight: 420,
            scrollKey: PageStorageKey('tool-output-${record.id}'),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                key: ValueKey('tool-result-${record.id}'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (view.components.isNotEmpty) ...[
                    for (var i = 0; i < view.components.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      _ComponentSpecRow(item: view.components[i]),
                    ],
                  ],
                  for (var i = 0; i < view.componentGroups.length; i++) ...[
                    if (view.components.isNotEmpty || i > 0)
                      const SizedBox(height: 10),
                    _SpecTagGroup(
                      label: view.componentGroups[i].label,
                      items: view.componentGroups[i].items,
                    ),
                  ],
                  if (view.helpers.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      '辅助函数',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: qy.ink2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final fn in view.helpers)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          fn,
                          style: QiaoyueTypography.mono(
                            fontSize: 11.5,
                            height: 17,
                            color: qy.ink,
                          ),
                        ),
                      ),
                  ],
                  for (final note in view.notes) ...[
                    const SizedBox(height: 8),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${note.label}：',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: qy.ink2,
                            ),
                          ),
                          TextSpan(
                            text: note.text,
                            style: TextStyle(
                              fontSize: 12,
                              height: 18 / 12,
                              color: qy.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (view.exampleCode case final String example) ...[
                    const SizedBox(height: 10),
                    Container(
                      decoration: BoxDecoration(
                        color: qy.code,
                        borderRadius: AppRadius.tagAll,
                        border: Border.all(color: qy.line),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ToolCodeView(code: example, language: 'xml'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ComponentSpecRow extends StatelessWidget {
  const _ComponentSpecRow({required this.item});

  final UiSpecComponentItem item;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.tagAll,
                border: Border.all(color: qy.line),
              ),
              child: Text(
                item.name,
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 16,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
            if (item.summary.isNotEmpty)
              Text(
                item.summary,
                style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
              ),
          ],
        ),
        if (item.attrs.isNotEmpty) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final attr in item.attrs.take(10))
                Text(
                  attr,
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    color: qy.ink3,
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _SpecTagGroup extends StatelessWidget {
  const _SpecTagGroup({required this.label, required this.items});

  final String label;
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: qy.ink2,
          ),
        ),
        const SizedBox(height: 5),
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: [
            for (final name in items)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: qy.code,
                  borderRadius: AppRadius.tagAll,
                  border: Border.all(color: qy.line),
                ),
                child: Text(
                  name,
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    color: qy.ink,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _UiSpecErrorBanner extends StatelessWidget {
  const _UiSpecErrorBanner({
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isError ? qy.errBg : qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: isError ? qy.err : qy.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isError) ...[
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: QiaoyueIcon(QiaoyueIcons.error, size: 14, color: qy.err),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              message,
              key: ValueKey('tool-result-$recordId'),
              style: TextStyle(
                fontSize: 12.5,
                height: 18 / 12.5,
                color: isError ? qy.err : qy.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }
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

int _listLength(Object? raw) => raw is List ? raw.length : 0;
