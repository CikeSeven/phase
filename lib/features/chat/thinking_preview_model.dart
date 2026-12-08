/// 思考流式预览纯逻辑模型：小节标题切片与结束后内容自适应停留时长计算。
///
/// 输入：累计思考原文、可视行数与结束前新排空的末尾行数。
/// 输出：[ThinkingPreviewSlice] 与严格落在 `1.5s ~ 2.5s` 的关闭前停留时长。
/// 副作用：无。
library;

import 'dart:math' as math;

import '../../core/theme/app_motion.dart';

/// 思考实时预览默认显示行数。
const int kDefaultThinkingPreviewLines = 5;

/// 思考实时预览切片：包含可选的锚定小节标题与当前小节正文。
class ThinkingPreviewSlice {
  const ThinkingPreviewSlice({
    required this.body,
    required this.sectionIndex,
    this.heading,
  });

  /// 当前活跃小节的纯文本标题（已去除 Markdown 标记）；无结构化小节时为 null。
  final String? heading;

  /// 当前小节正文；无标题时为完整思考文本。
  final String body;

  /// 已识别的小节序号（0 表示尚未出现小节标题）。
  final int sectionIndex;
}

final RegExp _markdownHeadingPattern = RegExp(r'^#{1,6}\s+(.+?)(?:\s+#+)?$');
final RegExp _boldHeadingPattern = RegExp(
  r'^\*\*(?!\s)(.+?)(?<!\s)\*\*\s*[:：]?$',
);
final RegExp _trailingColonPattern = RegExp(r'[:：]\s*$');

const int _maxHeadingLength = 80;

String? _extractThinkingHeading(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return null;

  final md = _markdownHeadingPattern.firstMatch(trimmed);
  if (md != null) {
    var title = md.group(1)!.trim();
    final innerBold = _boldHeadingPattern.firstMatch(title);
    if (innerBold != null && !innerBold.group(1)!.contains('**')) {
      title = innerBold.group(1)!.trim();
    }
    title = title.replaceFirst(_trailingColonPattern, '').trim();
    if (title.isNotEmpty && title.length <= _maxHeadingLength) {
      return title;
    }
    return null;
  }

  final bold = _boldHeadingPattern.firstMatch(trimmed);
  if (bold != null) {
    final inner = bold.group(1)!.trim();
    // 排除同行多段加粗（如「**A** 和 **B**」），仅识别独立小节标题行。
    if (inner.contains('**')) return null;
    final title = inner.replaceFirst(_trailingColonPattern, '').trim();
    if (title.isNotEmpty && title.length <= _maxHeadingLength) {
      return title;
    }
  }
  return null;
}

/// 从累计思考文本中提取当前最新小节。
///
/// 仅将已以换行结束的独立标题行（`### 标题` 或 `**标题**`）识别为小节头，
/// 避免流式输出行内加粗短语时误判抖动。
ThinkingPreviewSlice parseActiveThinkingSlice(String raw) {
  if (raw.isEmpty) {
    return const ThinkingPreviewSlice(body: '', sectionIndex: 0);
  }
  String? lastHeading;
  var lastBodyStart = 0;
  var headingCount = 0;

  var lineStart = 0;
  while (lineStart < raw.length) {
    final nl = raw.indexOf('\n', lineStart);
    if (nl < 0) break;
    final heading = _extractThinkingHeading(raw.substring(lineStart, nl));
    if (heading != null) {
      lastHeading = heading;
      lastBodyStart = nl + 1;
      headingCount++;
    }
    lineStart = nl + 1;
  }

  if (headingCount == 0) {
    return ThinkingPreviewSlice(body: raw, sectionIndex: 0);
  }
  final body = lastBodyStart < raw.length
      ? raw.substring(lastBodyStart).trimLeft()
      : '';
  return ThinkingPreviewSlice(
    heading: lastHeading,
    body: body,
    sectionIndex: headingCount,
  );
}

/// 从当前节正文中提取用于计算结束后停留时长的末尾可见片段。
///
/// - 从未滚动过（正文仍在 5 行内）：保留整段（上限 180 字符）；
/// - 结束后刚排空了堆积的新行（如末尾堆积 3 行）：按新露出的行数取末尾片段；
/// - 结束时已在末尾静止阅读：按约 2~3 行取末尾片段，既不突兀关闭也不过度拖延。
String extractThinkingHoldTail({
  required String body,
  required int visibleLines,
  required bool hasScrolled,
  required double drainedLinesAfterStop,
}) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) return '';

  final int maxChars;
  if (!hasScrolled) {
    maxChars = math.max(120, visibleLines * 36);
  } else if (drainedLinesAfterStop > 0.25) {
    final readLines = (drainedLinesAfterStop + 0.5).clamp(
      1.5,
      math.max(2, visibleLines).toDouble(),
    );
    maxChars = (readLines * 32).round();
  } else {
    maxChars = 75;
  }

  if (trimmed.length <= maxChars) return trimmed;
  var start = trimmed.length - maxChars;
  if (start > 0 &&
      start < trimmed.length &&
      (trimmed.codeUnitAt(start) & 0xFC00) == 0xDC00) {
    start++;
  }
  return trimmed.substring(start);
}

/// 根据思考结束时留在视野中的末尾内容计算关闭前停留时长（严格落在 `1.5s ~ 2.5s`）。
Duration computeThinkingPostStreamHold(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return AppMotion.thinkingHoldMin;

  // 按视觉阅读重量估算：全角/中文字符计 1.0，半角 ASCII 字符计 0.5，换行停顿计 8.0。
  var weight = 0.0;
  for (final unit in trimmed.codeUnits) {
    if (unit == 0x0A) {
      weight += 8.0;
    } else if (unit <= 0x7F) {
      weight += 0.5;
    } else {
      weight += 1.0;
    }
  }

  const minWeight = 12.0;
  const maxWeight = 120.0;
  final t = ((weight - minWeight) / (maxWeight - minWeight)).clamp(0.0, 1.0);
  final minMs = AppMotion.thinkingHoldMin.inMilliseconds;
  final maxMs = AppMotion.thinkingHoldMax.inMilliseconds;
  return Duration(milliseconds: (minMs + (maxMs - minMs) * t).round());
}
