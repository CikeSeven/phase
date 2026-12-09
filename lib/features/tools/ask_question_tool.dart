import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import 'ask_question_models.dart';
import 'tool.dart';

typedef AskUserQuestion = Future<AskQuestionResponse> Function(
  ToolContext context,
  List<AskQuestionItem> questions,
  RunCancellation cancellation,
);

/// 向用户提出结构化问题并等待回答（单选、多选或自由文本）。
///
/// 输入：1–4 道问题及可选预设选项。
/// 输出：包含每题选中项、自定义文本或跳过状态的结构化 JSON 回执。
/// 副作用：运行期间挂起当前调用并置运行状态为 `awaitingUser`，直到用户提交、不回答或停止运行。
class AskQuestionTool extends Tool {
  const AskQuestionTool([this.ask]);

  static const String toolName = 'ask_question';

  final AskUserQuestion? ask;

  @override
  String get name => toolName;

  @override
  String get description =>
      '向用户提出 1 到 4 个结构化问题以收集偏好、澄清需求或确认方案。支持单选、多选与自由文本；界面自动提供自定义输入与不回答操作。';

  @override
  ExecutionChannel get channel => ExecutionChannel.app;

  @override
  Set<String> get requiredCapabilities => const {};

  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'questions': {
        'type': 'array',
        'minItems': 1,
        'maxItems': kAskQuestionMaxCount,
        'description': '向用户提出的问题列表（1 到 4 题）。',
        'items': {
          'type': 'object',
          'properties': {
            'id': {'type': 'string', 'description': '题目唯一标识，用于回传答案映射。'},
            'header': {'type': 'string', 'description': '可选短标签（如「方案」「范围」）。'},
            'question': {'type': 'string', 'description': '展示给用户的完整问题文本。'},
            'options': {
              'type': 'array',
              'description': '可选预设选项；留空时仅展示自由文本输入。',
              'items': {
                'type': 'object',
                'properties': {
                  'label': {'type': 'string', 'description': '选项标题。'},
                  'description': {'type': 'string', 'description': '可选补充说明。'},
                },
                'required': ['label'],
                'additionalProperties': false,
              },
            },
            'multiSelect': {
              'type': 'boolean',
              'description': '是否允许多选，默认 false。',
            },
          },
          'required': ['question'],
          'additionalProperties': false,
        },
      },
    },
    'required': ['questions'],
    'additionalProperties': false,
  };

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final raw = arguments['questions'];
    if (raw is! List || raw.isEmpty) {
      return 'questions 须为包含 1–$kAskQuestionMaxCount 道问题的数组';
    }
    if (raw.length > kAskQuestionMaxCount) {
      return '单次提问最多包含 $kAskQuestionMaxCount 道问题';
    }
    final normalized = normalizeAskQuestions(arguments);
    if (normalized.isEmpty) {
      return '每道问题须提供非空的 question 文本';
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) {
    final questions = normalizeAskQuestions(arguments);
    if (questions.isEmpty) return '向用户提问';
    if (questions.length == 1) return '询问：${questions.first.question}';
    return '询问 ${questions.length} 个问题：${questions.first.question}';
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    cancellation.throwIfCancelled();
    final handler = ask;
    if (handler == null) {
      return const ToolOutcome.failure(
        '用户提问通道未绑定到当前运行',
        errorCode: 'unavailable',
      );
    }
    final questions = normalizeAskQuestions(arguments);
    if (questions.isEmpty) {
      return const ToolOutcome.failure(
        'questions 须至少包含一道有效问题',
        errorCode: 'invalidArguments',
      );
    }
    final response = await handler(context, questions, cancellation);
    cancellation.throwIfCancelled();
    if (response.isCancelled) {
      throw const ToolCancelled();
    }
    return ToolOutcome.success(response.toResultJson());
  }
}
