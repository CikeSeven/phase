import '../../../data/models/tool_call_record.dart';
import 'ask_question_models.dart';
import 'ask_question_tool.dart';

/// `ask_question` 工具的展示投影与纯文本格式化。
///
/// 输入：[ToolCallRecord]。
/// 输出：巧月卡片标题、单行目标摘要、右侧等宽状态摘要与可读中文文本（不暴露原始 JSON 键）。
/// 副作用：无。
String askQuestionToolRecordLabel(ToolCallRecord record) {
  final questions = normalizeAskQuestions(record.arguments);
  if (questions.length > 1) {
    return '询问 ${questions.length} 个问题';
  }
  return '询问用户';
}

String? askQuestionToolDetail(ToolCallRecord record) {
  final questions = normalizeAskQuestions(record.arguments);
  if (questions.isEmpty) return null;
  final first = questions.first;
  if (first.header != null && first.header!.isNotEmpty) {
    return '${first.header} · ${first.question}';
  }
  return first.question;
}

/// 完成态右侧精简摘要（对齐 `docs/rules/tool_cards.md §2.4`）。
String? askQuestionToolRightSummary(ToolCallRecord record) {
  if (record.toolName != AskQuestionTool.toolName) return null;
  if (record.status != ToolCallStatus.succeeded) return null;
  final response = AskQuestionResponse.tryParseResultJson(record.result);
  if (response == null) return '已回答';
  if (response.isDismissed) return '未回答';
  final total = response.answers.length;
  if (total == 0) return '已回答';
  final answeredCount = response.answers
      .where((item) => !item.skipped && item.hasAnswer)
      .length;
  if (answeredCount == 0) return '已跳过';
  if (total == 1) return '已回答';
  if (answeredCount == total) return '已答 $total 题';
  return '已答 $answeredCount / $total 题';
}

/// 将 `ask_question` 回执解包为人类可读中文文本（供纯文本回落与复制使用）。
String formatAskQuestionOutputText(
  ToolCallRecord record, {
  AskQuestionResponse? parsedResponse,
}) {
  final response =
      parsedResponse ?? AskQuestionResponse.tryParseResultJson(record.result);
  if (response == null) {
    final raw = record.result?.trim() ?? '';
    return raw;
  }
  if (response.isDismissed) {
    return '已选择不回答';
  }
  if (response.answers.isEmpty) {
    return '已回答';
  }
  final lines = <String>[];
  for (var i = 0; i < response.answers.length; i++) {
    final item = response.answers[i];
    final prefix = response.answers.length > 1 ? '${i + 1}. ' : '';
    final answerText = item.skipped || !item.hasAnswer
        ? '已跳过'
        : item.combinedValues.join('、');
    lines.add('$prefix${item.question}\n答：$answerText');
  }
  return lines.join('\n\n');
}

/// 生成待确认预览 / 复制用的问题纯文本。
String formatAskQuestionPromptText(List<AskQuestionItem> questions) {
  if (questions.isEmpty) return '';
  final lines = <String>[];
  for (var i = 0; i < questions.length; i++) {
    final item = questions[i];
    final prefix = questions.length > 1 ? '${i + 1}. ' : '';
    final header = item.header != null && item.header!.isNotEmpty
        ? '[${item.header}] '
        : '';
    final buffer = StringBuffer('$prefix$header${item.question}');
    if (item.options.isNotEmpty) {
      for (final option in item.options) {
        buffer.write('\n- ${option.label}');
        if (option.description != null && option.description!.isNotEmpty) {
          buffer.write('：${option.description}');
        }
      }
    }
    lines.add(buffer.toString());
  }
  return lines.join('\n\n');
}
