import 'dart:convert';

/// `ask_question` 单题中的一个预设选项。
class AskQuestionOption {
  const AskQuestionOption({required this.label, this.description});

  final String label;
  final String? description;

  Map<String, dynamic> toJson() => {
    'label': label,
    if (description != null && description!.isNotEmpty)
      'description': description,
  };
}

/// `ask_question` 中的单道问题定义。
class AskQuestionItem {
  const AskQuestionItem({
    required this.id,
    required this.question,
    this.header,
    this.options = const [],
    this.multiSelect = false,
  });

  final String id;
  final String question;
  final String? header;
  final List<AskQuestionOption> options;
  final bool multiSelect;

  Map<String, dynamic> toJson() => {
    'id': id,
    'question': question,
    if (header != null && header!.isNotEmpty) 'header': header,
    if (options.isNotEmpty)
      'options': [for (final option in options) option.toJson()],
    if (multiSelect) 'multiSelect': true,
  };
}

/// 运行时挂起的用户提问请求，绑定到固定运行与工具调用 ID。
class AskQuestionRequest {
  const AskQuestionRequest({
    required this.runId,
    required this.toolCallId,
    required this.questions,
    this.conversationId,
  });

  final String runId;
  final String toolCallId;
  final String? conversationId;
  final List<AskQuestionItem> questions;
}

/// 单道题的用户回答条目。
class AskQuestionAnswer {
  const AskQuestionAnswer({
    required this.id,
    required this.question,
    this.selected = const [],
    this.custom,
    this.skipped = false,
  });

  final String id;
  final String question;
  final List<String> selected;
  final String? custom;
  final bool skipped;

  bool get hasAnswer =>
      selected.isNotEmpty || (custom != null && custom!.trim().isNotEmpty);

  /// 合并展示用答案列表（选中项 + 自定义文本）。
  List<String> get combinedValues => [
    ...selected,
    if (custom != null && custom!.trim().isNotEmpty) custom!.trim(),
  ];

  Map<String, dynamic> toJson() => {
    'id': id,
    'question': question,
    'selected': selected,
    if (custom != null && custom!.trim().isNotEmpty) 'custom': custom!.trim(),
    'skipped': skipped,
  };

  static AskQuestionAnswer? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = _trimmedString(raw['id']) ?? '';
    final question = _trimmedString(raw['question']) ?? '';
    if (id.isEmpty && question.isEmpty) return null;
    final selected = <String>[];
    if (raw['selected'] case final List list) {
      for (final item in list) {
        final text = _trimmedString(item);
        if (text != null) selected.add(text);
      }
    }
    final custom = _trimmedString(raw['custom']);
    final skipped = raw['skipped'] == true;
    return AskQuestionAnswer(
      id: id,
      question: question,
      selected: selected,
      custom: custom,
      skipped: skipped,
    );
  }
}

/// 用户对提问请求的响应终态。
enum AskQuestionOutcomeKind { answered, dismissed, cancelled }

/// 用户对一组问题的完整回执；可序列化为工具结果 JSON 与反解用于面板展示。
class AskQuestionResponse {
  const AskQuestionResponse._({required this.kind, this.answers = const []});

  const AskQuestionResponse.answered(List<AskQuestionAnswer> answers)
    : this._(kind: AskQuestionOutcomeKind.answered, answers: answers);

  const AskQuestionResponse.dismissed()
    : this._(kind: AskQuestionOutcomeKind.dismissed);

  const AskQuestionResponse.cancelled()
    : this._(kind: AskQuestionOutcomeKind.cancelled);

  final AskQuestionOutcomeKind kind;
  final List<AskQuestionAnswer> answers;

  bool get isAnswered => kind == AskQuestionOutcomeKind.answered;
  bool get isDismissed => kind == AskQuestionOutcomeKind.dismissed;
  bool get isCancelled => kind == AskQuestionOutcomeKind.cancelled;

  String toResultJson() {
    if (isDismissed) {
      return jsonEncode({
        'status': 'dismissed',
        'answers': const <Map<String, dynamic>>[],
        'message': '用户选择不回答此问题。',
      });
    }
    return jsonEncode({
      'status': 'answered',
      'answers': [for (final item in answers) item.toJson()],
    });
  }

  static AskQuestionResponse? tryParseResultJson(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final status = decoded['status'];
    if (status == 'dismissed') {
      return const AskQuestionResponse.dismissed();
    }
    if (status == 'answered' && decoded['answers'] is List) {
      final parsed = <AskQuestionAnswer>[];
      for (final entry in decoded['answers'] as List) {
        final answer = AskQuestionAnswer.tryFromJson(entry);
        if (answer != null) parsed.add(answer);
      }
      return AskQuestionResponse.answered(parsed);
    }
    return null;
  }
}

const int kAskQuestionMaxCount = 4;
const int kAskQuestionMaxOptions = 8;

/// 将模型传入参数规范化为可执行的题目列表。
///
/// 对缺省或重复的题目 `id` 自动补齐去重，同时宽容处理字符串形式选项与下划线 `multi_select`。
List<AskQuestionItem> normalizeAskQuestions(Map<String, dynamic> arguments) {
  final rawQuestions = arguments['questions'];
  if (rawQuestions is! List) return const [];

  final usedIds = <String>{};
  final result = <AskQuestionItem>[];
  for (final raw in rawQuestions) {
    if (result.length >= kAskQuestionMaxCount) break;
    if (raw is! Map) continue;
    final question = _trimmedString(raw['question']);
    if (question == null) continue;

    var id = _trimmedString(raw['id']) ?? '';
    if (id.isEmpty || usedIds.contains(id)) {
      var suffix = result.length + 1;
      id = 'q$suffix';
      while (usedIds.contains(id)) {
        suffix++;
        id = 'q$suffix';
      }
    }
    usedIds.add(id);

    final header = _trimmedString(raw['header']);
    final multiSelect =
        raw['multiSelect'] == true || raw['multi_select'] == true;
    final options = _normalizeOptions(raw['options']);

    result.add(
      AskQuestionItem(
        id: id,
        question: question,
        header: header,
        options: options,
        multiSelect: multiSelect,
      ),
    );
  }
  return result;
}

List<AskQuestionOption> _normalizeOptions(Object? rawOptions) {
  if (rawOptions is! List) return const [];
  final seen = <String>{};
  final out = <AskQuestionOption>[];
  for (final raw in rawOptions) {
    if (out.length >= kAskQuestionMaxOptions) break;
    String? label;
    String? description;
    if (raw is String) {
      label = _trimmedString(raw);
    } else if (raw is Map) {
      label = _trimmedString(raw['label']);
      description = _trimmedString(raw['description']);
    }
    if (label == null || !seen.add(label)) continue;
    out.add(AskQuestionOption(label: label, description: description));
  }
  return out;
}

String? _trimmedString(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
