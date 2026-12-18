import '../../../../data/datasources/local/conversation_search_fts.dart';
import '../../../../data/models/chat_message.dart';

/// 主动上下文检索查询计划（本地纯规则构造，首版不引入每轮额外模型调用）。
///
/// 职责边界：
/// - 输入：当前用户输入、近期历史消息与当前项目名称；
/// - 输出：检索词、抽取的实体词、是否为普通通用问答以及是否包含显式回忆/延续信号；
/// - 副作用：无。
class ContextQueryPlan {
  const ContextQueryPlan({
    required this.queryText,
    required this.retrievalQuery,
    required this.entities,
    required this.isOrdinaryQa,
    required this.explicitRecallCue,
    required this.mentionsEnvironment,
  });

  final String queryText;
  final String retrievalQuery;
  final Set<String> entities;
  final bool isOrdinaryQa;
  final bool explicitRecallCue;
  final bool mentionsEnvironment;
}

/// 根据当前用户消息、近期对话、实体与显式引用构造检索查询。
ContextQueryPlan buildContextQueryPlan({
  required String currentInput,
  List<ChatMessage> recentMessages = const [],
  String? projectName,
}) {
  final trimmed = currentInput.trim();
  final entities = <String>{};
  if (projectName != null && projectName.trim().isNotEmpty) {
    entities.add(projectName.trim());
  }

  // 抽取文件路径、代码标识符、反引号片段与中英文专名。
  for (final match in _pathOrCodePattern.allMatches(trimmed)) {
    final token = match.group(0)?.trim();
    if (token != null && token.length >= 2 && token.length <= 64) {
      entities.add(token);
    }
  }
  for (final match in _quotedPattern.allMatches(trimmed)) {
    final token = match.group(1)?.trim();
    if (token != null && token.length >= 2 && token.length <= 40) {
      entities.add(token);
    }
  }

  final explicitRecallCue = _explicitRecallPatterns.any(
    (p) => p.hasMatch(trimmed),
  );
  final mentionsEnvironment = _environmentPatterns.any(
    (p) => p.hasMatch(trimmed),
  );

  final recentUserHints = <String>[];
  if (trimmed.length < 36 || explicitRecallCue) {
    // 短追问或显式回忆词时，补充最近 2 条用户发言中的实体与关键片段以补全指代。
    final recentUsers = recentMessages
        .where((m) => m.role == ChatRole.user && m.text.trim().isNotEmpty)
        .toList();
    final tail = recentUsers.length <= 3
        ? recentUsers
        : recentUsers.sublist(recentUsers.length - 3);
    for (final msg in tail) {
      final text = msg.text.trim();
      if (text == trimmed) continue;
      final terms = extractSearchHighlightTerms(text).take(6);
      recentUserHints.addAll(terms);
    }
  }

  final isOrdinaryQa = _detectOrdinaryQa(
    trimmed,
    explicitRecallCue: explicitRecallCue,
    hasProject: projectName != null && projectName.trim().isNotEmpty,
  );

  final queryParts = <String>[
    if (trimmed.isNotEmpty) trimmed,
    if (projectName != null && projectName.trim().isNotEmpty && !isOrdinaryQa)
      projectName.trim(),
    if (recentUserHints.isNotEmpty && !isOrdinaryQa)
      recentUserHints.take(6).join(' '),
  ];

  return ContextQueryPlan(
    queryText: trimmed,
    retrievalQuery: queryParts.join(' ').trim(),
    entities: entities,
    isOrdinaryQa: isOrdinaryQa,
    explicitRecallCue: explicitRecallCue,
    mentionsEnvironment: mentionsEnvironment,
  );
}

bool _detectOrdinaryQa(
  String text, {
  required bool explicitRecallCue,
  required bool hasProject,
}) {
  if (explicitRecallCue) return false;
  if (text.isEmpty) return true;
  if (_greetingPattern.hasMatch(text)) return true;
  if (_mathOnlyPattern.hasMatch(text)) return true;
  if (_personalPronounPattern.hasMatch(text)) return false;
  if (hasProject && text.length >= 8) return false;
  // 典型的独立知识问答 / 翻译 / 概念解释，提高相关度门槛，避免注入无关个人历史。
  if (_genericKnowledgePattern.hasMatch(text)) return true;
  return text.runes.length <= 14 && !_projectWorkPattern.hasMatch(text);
}

final _pathOrCodePattern = RegExp(
  r'(?:[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+|[A-Za-z_][A-Za-z0-9_]{2,}\.[a-z0-9]{1,8}|[A-Z][a-z]+[A-Z][A-Za-z0-9]*)',
);
final _quotedPattern = RegExp(r'[「『"“‘`《]([^」』"”’`》]{2,40})[」』"”’`》]');

final _explicitRecallPatterns = [
  RegExp(
    r'(之前|上次|前面| earlier|last time|previously|remember|recall)',
    caseSensitive: false,
  ),
  RegExp(r'(还记得|按我|照我|我习惯|我偏好|我喜欢|我之前|我说过|我们讨论|继续那个|继续上次|我的项目|我的配置)'),
  RegExp(r'(记住|忘掉|别再记|纠正一下|更新一下记忆)'),
];

final _environmentPatterns = [
  RegExp(
    r'(今天|明天|昨天|现在几点|星期几|周几|日期|时间|时区|工作区|目录|当前环境|设备|系统|today|tomorrow|time|timezone|workspace)',
    caseSensitive: false,
  ),
];

final _greetingPattern = RegExp(
  r'^(你好|您好|嗨|哈喽|早上好|晚上好|谢谢|感谢|hi|hello|hey|thanks|thank you|ok|好的)[！!。.?？\s]*$',
  caseSensitive: false,
);

final _mathOnlyPattern = RegExp(r'^[\d\s+\-*/()=.^%等于几多少?？]+$');

final _personalPronounPattern = RegExp(
  r'(我的|帮我|给我|我在|我要|我准备|我打算|我们|咱|my\s|our\s)',
  caseSensitive: false,
);

final _genericKnowledgePattern = RegExp(
  r'^(什么是|介绍一下|解释一下|翻译|把.+翻译成|.+和.+的区别|为什么.+会|如何用|怎么写|what is|explain|translate|difference between)',
  caseSensitive: false,
);

final _projectWorkPattern = RegExp(
  r'(项目|需求|方案|重构|接口|部署|迁移|报错|bug|issue|pr|提交|发布|进度)',
  caseSensitive: false,
);
