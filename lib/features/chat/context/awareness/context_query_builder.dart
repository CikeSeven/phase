import 'dart:math' as math;

import '../../../../data/datasources/local/conversation_search_fts.dart';
import '../../../../data/datasources/local/memory_search_fts.dart';
import '../../../../data/models/chat_message.dart';

/// 主动上下文检索查询计划（纯本地零模型调用规则构造）。
///
/// 职责边界：
/// - 输入：当前用户输入、近期历史消息与当前项目名称；
/// - 输出：纯净用户查询、本地检索词、实体集合，以及自指问句/纯闲聊/显式回忆/话题切换/普通问答/环境提及分类；
/// - 副作用：无。
class ContextQueryPlan {
  const ContextQueryPlan({
    required this.queryText,
    required this.retrievalQuery,
    required this.entities,
    required this.isOrdinaryQa,
    required this.explicitRecallCue,
    required this.mentionsEnvironment,
    String? minimalUserQuery,
    this.isSelfInfoQuery = false,
    this.isPureChitChat = false,
    this.hasTopicShift = false,
  }) : minimalUserQuery = minimalUserQuery ?? queryText;

  final String queryText;
  final String retrievalQuery;

  /// 纯净用户输入文本（不含拼入的项目名或历史提示，用于获准的远端向量查询）。
  final String minimalUserQuery;
  final Set<String> entities;
  final bool isOrdinaryQa;
  final bool isSelfInfoQuery;
  final bool isPureChitChat;
  final bool explicitRecallCue;
  final bool hasTopicShift;
  final bool mentionsEnvironment;
}

/// 统一判断用户输入是否涉及时间、日期、时区或宿主工作区环境（与 `HostEnvironmentSource` 共用口径）。
bool hasEnvironmentContextCue(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return false;
  return _environmentPatterns.any((p) => p.hasMatch(trimmed));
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

  final isSelfInfoQuery = _selfInfoPatterns.any((p) => p.hasMatch(trimmed));
  final explicitRecallCue =
      _explicitRecallPatterns.any((p) => p.hasMatch(trimmed)) ||
      _isShortFollowUpRecall(trimmed);
  final mentionsEnvironment = hasEnvironmentContextCue(trimmed);
  final isPureChitChat = _detectPureChitChat(
    trimmed,
    isSelfInfoQuery: isSelfInfoQuery,
    explicitRecallCue: explicitRecallCue,
  );
  final hasProject = projectName != null && projectName.trim().isNotEmpty;
  final isOrdinaryQa = _detectOrdinaryQa(
    trimmed,
    isPureChitChat: isPureChitChat,
    isSelfInfoQuery: isSelfInfoQuery,
    explicitRecallCue: explicitRecallCue,
    hasProject: hasProject,
  );
  final hasTopicShift = _detectTopicShift(
    trimmed,
    recentMessages: recentMessages,
    isPureChitChat: isPureChitChat,
    isShortFollowUp: _isShortFollowUpRecall(trimmed),
  );

  final recentUserHints = <String>[];
  if (trimmed.isNotEmpty &&
      !isPureChitChat &&
      (trimmed.runes.length < 36 || explicitRecallCue)) {
    // 短追问或显式回忆词时，补充最近 2 条历史用户发言中的实体与关键片段以补全指代。
    final prevUsers = _previousUserTexts(recentMessages, current: trimmed);
    for (final text in prevUsers) {
      final terms = extractSearchHighlightTerms(text).take(6);
      recentUserHints.addAll(terms);
    }
  }

  final queryParts = <String>[
    if (trimmed.isNotEmpty) trimmed,
    if (hasProject && !isOrdinaryQa && !isPureChitChat) projectName.trim(),
    if (recentUserHints.isNotEmpty &&
        !isOrdinaryQa &&
        !isPureChitChat &&
        !hasTopicShift)
      recentUserHints.take(6).join(' '),
  ];

  return ContextQueryPlan(
    queryText: trimmed,
    retrievalQuery: queryParts.join(' ').trim(),
    minimalUserQuery: trimmed,
    entities: entities,
    isOrdinaryQa: isOrdinaryQa,
    isSelfInfoQuery: isSelfInfoQuery,
    isPureChitChat: isPureChitChat,
    explicitRecallCue: explicitRecallCue,
    hasTopicShift: hasTopicShift,
    mentionsEnvironment: mentionsEnvironment,
  );
}

bool _detectPureChitChat(
  String text, {
  required bool isSelfInfoQuery,
  required bool explicitRecallCue,
}) {
  if (text.isEmpty) return true;
  if (isSelfInfoQuery || explicitRecallCue) return false;
  if (_greetingOrAckPattern.hasMatch(text)) return true;
  if (_mathOnlyPattern.hasMatch(text)) return true;
  return false;
}

bool _isShortFollowUpRecall(String text) {
  if (text.isEmpty || text.runes.length > 16) return false;
  if (_shortFollowUpPattern.hasMatch(text)) return true;
  if (_shortWhatAboutPattern.hasMatch(text)) return true;
  return false;
}

bool _detectOrdinaryQa(
  String text, {
  required bool isPureChitChat,
  required bool isSelfInfoQuery,
  required bool explicitRecallCue,
  required bool hasProject,
}) {
  if (isSelfInfoQuery || explicitRecallCue) return false;
  if (isPureChitChat) return true;
  if (_personalPronounPattern.hasMatch(text)) return false;
  if (_projectWorkPattern.hasMatch(text)) return false;
  if (hasProject &&
      text.runes.length >= 8 &&
      !_genericKnowledgePattern.hasMatch(text)) {
    return false;
  }
  // 仅明确通用知识问答 / 翻译 / 概念解释归为普通问答，不再因短句长度粗暴拦截。
  return _genericKnowledgePattern.hasMatch(text);
}

List<String> _previousUserTexts(
  List<ChatMessage> recentMessages, {
  required String current,
}) {
  final users = <String>[];
  var skippedLatestDuplicate = false;
  for (var i = recentMessages.length - 1; i >= 0 && users.length < 2; i--) {
    final msg = recentMessages[i];
    if (msg.role != ChatRole.user) continue;
    final text = msg.text.trim();
    if (text.isEmpty) continue;
    if (!skippedLatestDuplicate && text == current) {
      skippedLatestDuplicate = true;
      continue;
    }
    users.add(text);
  }
  return users;
}

bool _detectTopicShift(
  String current, {
  required List<ChatMessage> recentMessages,
  required bool isPureChitChat,
  required bool isShortFollowUp,
}) {
  if (current.isEmpty || isPureChitChat) return false;
  final prevUsers = _previousUserTexts(recentMessages, current: current);
  if (prevUsers.isEmpty) return false;

  if (_explicitTopicShiftPattern.hasMatch(current)) {
    return true;
  }
  if (isShortFollowUp || _shortContinuationPrefixPattern.hasMatch(current)) {
    return false;
  }
  if (current.runes.length < 6) return false;

  final currentTokens = _meaningfulTokens(current);
  if (currentTokens.length < 2) return false;
  final prevTokens = <String>{};
  for (final prev in prevUsers) {
    prevTokens.addAll(_meaningfulTokens(prev));
  }
  if (prevTokens.isEmpty) return false;

  var overlap = 0;
  for (final token in currentTokens) {
    if (prevTokens.contains(token)) overlap++;
  }
  final denom = math.min(currentTokens.length, prevTokens.length);
  if (denom == 0) return false;
  return (overlap / denom) < 0.12;
}

Set<String> _meaningfulTokens(String text) {
  final raw = extractSemanticTokens(text);
  if (raw.isEmpty) return const {};
  return {
    for (final token in raw)
      if (!_topicShiftStopTokens.contains(token)) token,
  };
}

final _pathOrCodePattern = RegExp(
  r'(?:[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+|[A-Za-z_][A-Za-z0-9_]{2,}\.[a-z0-9]{1,8}|[A-Z][a-z]+[A-Z][A-Za-z0-9]*)',
);
final _quotedPattern = RegExp(r'[「『"“‘`《]([^」』"”’`》]{2,40})[」』"”’`》]');

final _selfInfoPatterns = [
  RegExp(
    r'(我叫什么|我叫啥|我的名字|我名字|叫我什么|怎么称呼我|应该怎么称呼|称呼我|我是谁|我住哪|我在哪|我的职业|我是做什么的|我做什么工作|我的工作|我的背景|关于我|你记得我|你知道我是|你对我了解|我的偏好|我的习惯|我的时区|我常用时区)',
  ),
  RegExp(
    r"\b(who am i|what(?:'s| is) my name|my name|how should you (?:call|address) me|where do i live|what do i do|my occupation|my job|my timezone|about me|do you remember me|what do you know about me)\b",
    caseSensitive: false,
  ),
];

final _explicitRecallPatterns = [
  RegExp(
    r'(之前|上次|前面|\bearlier\b|\blast time\b|\bpreviously\b|\bremember\b|\brecall\b)',
    caseSensitive: false,
  ),
  RegExp(r'(还记得|按我|照我|我习惯|我偏好|我喜欢|我之前|我说过|我们讨论|继续那个|继续上次|我的项目|我的配置)'),
  RegExp(r'(记住|忘掉|别再记|纠正一下|更新一下记忆)'),
];

final _shortFollowUpPattern = RegExp(
  r'^(?:然后呢|后来呢|还有呢|接着说|继续说|继续吧|继续|那刚才|那前面|那上次|那后来|那之后|展开说说|详细说说|再说说)[？?!！。.\s]*$',
);

final _shortWhatAboutPattern = RegExp(
  r'^那[\u4e00-\u9fffA-Za-z0-9_]{1,8}(?:呢|怎么样|咋样|咋办|怎么办)[？?!！。.\s]*$',
);

final _explicitTopicShiftPattern = RegExp(
  r'(换个话题|换个任务|换一个问题|先不管|先停下.*改|别.+了.*改|改为做|改做|先帮我处理另一个|顺便问一下|顺便帮我|另外帮我|另一个问题|重新开个|\b(?:switch to|instead of|different topic|new task|unrelated)\b)',
  caseSensitive: false,
);

final _shortContinuationPrefixPattern = RegExp(
  r'^(?:那|这个|那个|继续|接着|然后|顺便把|再把|补充一下|再改一下|好的|收到)',
);

final _environmentPatterns = [
  RegExp(
    r'(今天|昨天|明天|后天|前天|本周|下周|上周|本月|下月|今年|去年|明年|周几|星期|日期|几号|几点|现在几点|现在时间|当前时间|时间|时区|日程|截止|倒计时|提醒|系统|平台|设备|工作区|目录|当前环境|\b(?:today|tomorrow|yesterday|date|time|timezone|weekday|schedule|deadline|calendar|platform|workspace)\b)',
    caseSensitive: false,
  ),
];

final _greetingOrAckPattern = RegExp(
  r'^(?:你好|您好|嗨|哈喽|早安|早上好|中午好|下午好|晚上好|晚安|谢谢|感谢|多谢|辛苦了|好的|好|好呀|好哒|嗯|嗯嗯|哦|行|收到|明白|知道了|可以|没问题|hi|hello|hey|thanks|thank you|thx|ok|okay|got it|sure|yes|no|yep|nope)[！!。.?？,，\s]*$',
  caseSensitive: false,
);

final _mathOnlyPattern = RegExp(r'^[\d\s+\-*/()=.^%等于几多少?？]+$');

final _personalPronounPattern = RegExp(
  r'(我的|帮我|给我|我在|我要|我准备|我打算|我们|咱|对我|\bmy\b|\bour\b|\bme\b)',
  caseSensitive: false,
);

final _genericKnowledgePattern = RegExp(
  r'^(?:什么是|介绍一下|解释一下|请解释|翻译|把.+翻译成|.+和.+的区别|为什么.+会|如何用|怎么写|what is|explain|translate|difference between)',
  caseSensitive: false,
);

final _projectWorkPattern = RegExp(
  r'(项目|需求|方案|重构|接口|部署|迁移|报错|审批|排期|看板|阻塞|bug|issue|pr|提交|发布|进度)',
  caseSensitive: false,
);

const _topicShiftStopTokens = <String>{
  '帮我',
  '给我',
  '一下',
  '这个',
  '那个',
  '什么',
  '怎么',
  '如何',
  '可以',
  '是否',
  '需要',
  '应该',
  '请问',
  '现在',
  '当前',
  'the',
  'and',
  'for',
  'with',
  'that',
  'this',
  'from',
  'have',
  'please',
  'help',
  'can',
  'you',
};
