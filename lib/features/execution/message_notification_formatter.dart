/// 消息通知纯文本格式化工具。
///
/// 职责边界：
/// - 输入：AI 原始回复、错误信息或会话标题。
/// - 输出：去除 Markdown 标记且符合行数上限的通知文案（无外部副作用）。
abstract final class MessageNotificationFormatter {
  static const String ongoingFallback = '消息生成中';
  static const String completedFallback = '已生成新内容';
  static const String failedFallback = '回复生成失败';
  static const String retryingHint = '正在自动重试';
  static const String defaultConversationTitle = '新对话';

  /// 常驻单行通知的字符上限，由系统在设备实际宽度处尾部省略。
  static const int ongoingMaxChars = 120;

  /// 两行通知单行视觉宽度（ASCII 记 1，中文等宽字符记 2），兼顾常见手机通知栏宽度。
  static const int twoLineMaxUnitsPerLine = 42;
  static const int twoLineMaxTotalUnits = twoLineMaxUnitsPerLine * 2;

  static final RegExp _htmlBreakPattern = RegExp(
    r'<br\s*/?>',
    caseSensitive: false,
  );
  static final RegExp _fenceLinePattern = RegExp(r'^\s*(?:```|~~~)');
  static final RegExp _ruleLinePattern = RegExp(
    r'^\s*([-*_])(?:\s*\1){2,}\s*$',
  );
  static final RegExp _tableSeparatorPattern = RegExp(
    r'^\s*\|?(?:\s*:?-+:?\s*\|)+\s*:?-+:?\s*\|?\s*$',
  );
  static final RegExp _blockquotePattern = RegExp(r'^(?:\s*>\s*)+');
  static final RegExp _headingPattern = RegExp(r'^#{1,6}\s+');
  static final RegExp _bulletPattern = RegExp(
    r'^(?:[-*+]\s+(?:\[[ xX]\]\s+)?)',
  );
  static final RegExp _imagePattern = RegExp(r'!\[([^\]]*)\]\([^)]*\)');
  static final RegExp _linkPattern = RegExp(r'\[([^\]]+)\]\([^)]*\)');
  static final RegExp _inlineCodePattern = RegExp(r'`([^`]+)`');
  static final RegExp _boldItalicPattern = RegExp(
    r'\*\*\*([^*]+)\*\*\*|___([^_]+)___',
  );
  static final RegExp _boldPattern = RegExp(r'\*\*([^*]+)\*\*|__([^_]+)__');
  static final RegExp _strikePattern = RegExp(r'~~([^~]+)~~');
  static final RegExp _italicStarPattern = RegExp(r'\*([^*\n]+)\*');
  static final RegExp _italicUnderscorePattern = RegExp(
    r'(^|[\s(（\[【])_([^_\n]+)_(?=$|[\s)）\]】.,!?;:，。！？；：])',
  );
  static final RegExp _unclosedMarkerPattern = RegExp(
    r'^(?:\*{1,3}|__|~~|`)+|(?:\*{1,3}|__|~~|`)+$',
  );
  static final RegExp _horizontalSpacesPattern = RegExp(r'[ \t]+');

  /// 清洗 Markdown 标记并保留有意义的自然段换行。
  static String cleanMarkdown(String raw) {
    if (raw.trim().isEmpty) return '';
    final normalized = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(_htmlBreakPattern, '\n');
    final lines = <String>[];
    for (final rawLine in normalized.split('\n')) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;
      if (_fenceLinePattern.hasMatch(trimmed)) continue;
      if (_ruleLinePattern.hasMatch(trimmed)) continue;
      if (_tableSeparatorPattern.hasMatch(trimmed)) continue;

      var line = trimmed;
      line = line.replaceFirst(_blockquotePattern, '');
      line = line.replaceFirst(_headingPattern, '');
      line = line.replaceFirst(_bulletPattern, '');

      if (line.contains('|') && (line.startsWith('|') || line.endsWith('|'))) {
        line = line.replaceAll('|', ' ');
      }

      line = line.replaceAllMapped(_imagePattern, (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(_linkPattern, (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(_inlineCodePattern, (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(
        _boldItalicPattern,
        (m) => m.group(1) ?? m.group(2) ?? '',
      );
      line = line.replaceAllMapped(
        _boldPattern,
        (m) => m.group(1) ?? m.group(2) ?? '',
      );
      line = line.replaceAllMapped(_strikePattern, (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(_italicStarPattern, (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(
        _italicUnderscorePattern,
        (m) => '${m.group(1) ?? ''}${m.group(2) ?? ''}',
      );
      // 流式输出尚未闭合时，顺手去掉裸露在首尾的 Markdown 强调符号。
      line = line.replaceAll(_unclosedMarkerPattern, '');
      line = line.replaceAll(_horizontalSpacesPattern, ' ').trim();
      if (line.isNotEmpty) {
        lines.add(line);
      }
    }
    return lines.join('\n');
  }

  /// 生成进行中常驻通知的单行正文预览；无有效正文时返回 null（调用方保持「消息生成中」）。
  static String? ongoingSingleLine(String raw) {
    final cleaned = cleanMarkdown(raw);
    if (cleaned.isEmpty) return null;
    final singleLine = cleaned
        .replaceAll('\n', ' ')
        .replaceAll(_horizontalSpacesPattern, ' ')
        .trim();
    if (singleLine.isEmpty) return null;
    return _truncateRunes(singleLine, ongoingMaxChars);
  }

  /// 生成后台完成 / 失败弹出通知的正文，严格控制在最多两行。
  static String twoLinePreview(
    String raw, {
    String fallback = completedFallback,
  }) {
    final cleaned = cleanMarkdown(raw);
    if (cleaned.isEmpty) return fallback;
    final lines = cleaned.split('\n');
    final first = lines.first;
    if (lines.length == 1) {
      return _truncateByVisualUnits(first, twoLineMaxTotalUnits);
    }
    if (_visualUnits(first) > twoLineMaxUnitsPerLine) {
      // 首段本身已超过一行，折行后即占满两行，不再拼接第二段以免溢出到第三行。
      return _truncateByVisualUnits(
        first,
        twoLineMaxTotalUnits,
        forceEllipsis: true,
      );
    }
    final second = lines[1];
    final hasMoreLines = lines.length > 2;
    final truncatedSecond = _truncateByVisualUnits(
      second,
      twoLineMaxUnitsPerLine,
      forceEllipsis: hasMoreLines,
    );
    return '$first\n$truncatedSecond';
  }

  /// 构造后台失败或首次重试失败通知的正文（最多两行）。
  static String failureBody(String? errorMessage, {required bool retrying}) {
    final cleaned = cleanMarkdown(errorMessage ?? '');
    final singleLine = cleaned
        .replaceAll('\n', ' ')
        .replaceAll(_horizontalSpacesPattern, ' ')
        .trim();
    final reason = singleLine.isEmpty ? failedFallback : singleLine;
    if (!retrying) {
      return twoLinePreview(reason, fallback: failedFallback);
    }
    final firstLine = _truncateByVisualUnits(reason, twoLineMaxUnitsPerLine);
    return '$firstLine\n$retryingHint';
  }

  /// 规范化完成 / 失败通知的会话标题。
  static String conversationTitle(String? rawTitle) {
    final normalized = (rawTitle ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return defaultConversationTitle;
    return _truncateRunes(normalized, 60);
  }

  static String _truncateRunes(String value, int maxRunes) {
    final buffer = StringBuffer();
    var count = 0;
    for (final rune in value.runes) {
      if (count >= maxRunes) {
        return '${buffer.toString().trimRight()}…';
      }
      buffer.writeCharCode(rune);
      count++;
    }
    return value;
  }

  static String _truncateByVisualUnits(
    String value,
    int maxUnits, {
    bool forceEllipsis = false,
  }) {
    final buffer = StringBuffer();
    var units = 0;
    var truncated = false;
    for (final rune in value.runes) {
      final w = _runeVisualWidth(rune);
      if (units + w > maxUnits) {
        truncated = true;
        break;
      }
      buffer.writeCharCode(rune);
      units += w;
    }
    if (!truncated && !forceEllipsis) return value;
    final prefix = buffer.toString().trimRight();
    if (prefix.endsWith('…')) return prefix;
    return '$prefix…';
  }

  static int _visualUnits(String value) {
    var total = 0;
    for (final rune in value.runes) {
      total += _runeVisualWidth(rune);
    }
    return total;
  }

  static int _runeVisualWidth(int rune) {
    if (rune <= 0x7F) return 1;
    // 常见东亚全角、CJK、假名、韩文及 Emoji 按双倍宽度计。
    if ((rune >= 0x1100 && rune <= 0x115F) ||
        (rune >= 0x2E80 && rune <= 0xA4CF) ||
        (rune >= 0xAC00 && rune <= 0xD7A3) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        (rune >= 0xFE10 && rune <= 0xFE6F) ||
        (rune >= 0xFF00 && rune <= 0xFF60) ||
        (rune >= 0xFFE0 && rune <= 0xFFE6) ||
        rune >= 0x1F300) {
      return 2;
    }
    return 1;
  }
}
