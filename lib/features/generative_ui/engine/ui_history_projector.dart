import 'dart:convert';

import '../../../data/models/message_part.dart';

/// 历史生成式 UI 模型上下文投影器（对齐 Issue #43 §6）。
///
/// 完整 UI 源码始终留在本地消息记录中；发给模型时：
/// - 近期助手消息保留原文（方便跨轮次修改 v1->v2），或
/// - 较远历史块投影为精简 JSON 摘要 + `sourceRef`（可通过 `read_history` 回读完整描述），
///   避免每轮重复回放大量 UI 源码占用上下文。
abstract final class UiHistoryProjector {
  /// 默认保留最近若干条助手消息的完整 UI 源码，更早的投影为精简 JSON。
  static const int defaultFullSourceTailAssistants = 2;

  /// 将单个 [GeneratedUiPart] 投影为模型可读文本。
  static String projectPart(
    GeneratedUiPart part, {
    required bool keepFullSource,
    Map<String, Object?>? submittedState,
  }) {
    if (keepFullSource &&
        part.status == GeneratedUiStatus.ready &&
        part.rawSource.isNotEmpty) {
      return part.rawSource;
    }

    final summary = part.summary.trim().isNotEmpty
        ? part.summary.trim()
        : (part.title?.trim().isNotEmpty == true ? part.title!.trim() : '生成界面');

    final payload = <String, Object?>{
      'type': 'generated_ui',
      'id': part.uiId,
      if (part.revision > 1) 'revision': part.revision,
      if (part.title != null && part.title!.trim().isNotEmpty)
        'title': part.title!.trim(),
      'summary': summary,
      if (submittedState != null && submittedState.isNotEmpty)
        'submittedState': submittedState,
      'sourceRef': part.blockId,
    };
    return jsonEncode(payload);
  }

  /// 将单个 [WritingBlockPart] 投影为模型可读文本（近期保留原稿，更早投影为精简摘要 + `sourceRef`）。
  static String projectWritingBlock(
    WritingBlockPart part, {
    required bool keepFullSource,
  }) {
    if (keepFullSource &&
        part.status == WritingBlockStatus.ready &&
        part.content.trim().isNotEmpty) {
      return part.rawSource.isNotEmpty ? part.rawSource : part.content;
    }

    final clean = part.content.trim().replaceAll(RegExp(r'\s+'), ' ');
    final excerpt = clean.length > 160 ? '${clean.substring(0, 160)}…' : clean;
    final payload = <String, Object?>{
      'type': 'writing_block',
      'id': part.draftId,
      if (part.revision > 1) 'revision': part.revision,
      'kind': part.kind,
      if (part.title.trim().isNotEmpty) 'title': part.title.trim(),
      if (excerpt.isNotEmpty) 'excerpt': excerpt,
      'sourceRef': part.blockId,
    };
    return jsonEncode(payload);
  }

  /// 将用户侧 [UiEventPart] 投影为模型清晰可辨的结构化文本。
  static String projectUserEvent(UiEventPart part) {
    switch (part.kind) {
      case UiEventKind.stateSnapshot:
        return part.observationText ?? '';
      case UiEventKind.followup:
        return part.summary;
      case UiEventKind.submit:
        final buf = StringBuffer('提交「${part.title}」');
        if (part.revision > 1) buf.write(' v${part.revision}');
        if (part.fields.isNotEmpty) {
          buf.writeln('：');
          for (final f in part.fields) {
            buf.writeln('- ${f.label}：${f.value}');
          }
        } else if (part.summary.isNotEmpty) {
          buf.write('：${part.summary}');
        }
        return buf.toString().trim();
      case UiEventKind.toolFeedback:
        final buf = StringBuffer('「${part.title}」执行结果：');
        if (part.summary.isNotEmpty) {
          buf.write(part.summary);
        }
        if (part.fields.isNotEmpty) {
          for (final f in part.fields) {
            buf.write('\n- ${f.label}：${f.value}');
          }
        }
        return buf.toString().trim();
    }
  }
}
