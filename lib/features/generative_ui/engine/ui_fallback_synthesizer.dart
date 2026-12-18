import '../models/ui_document.dart';
import '../models/ui_node.dart';

/// 生成式 UI 降级正文合成器（三级兜底链路中的第 1 / 2 级纯文本提取）。
///
/// 职责边界：
/// - 输入：解析失败、不完整、版本不兼容或功能关闭时的 [UiDocument] 或原始协议片段；
/// - 输出：干净可读的 Markdown / 纯文本正文（去除内部 XML 标签、未求值 `{expr}` 与协议属性）；
/// - 副作用：无；无法提取任何可读正文时返回空串，由上层渲染克制兜底卡片。
abstract final class UiFallbackSynthesizer {
  static final _exprPattern = RegExp(r'\{[^{}]*\}');
  static final _xmlTagPattern = RegExp(
    r'</?[A-Za-z][A-Za-z0-9_-]*(?:\s[^>]*)?/?>',
  );
  static final _unclosedTagTailPattern = RegExp(
    r'<[A-Za-z][A-Za-z0-9_-]*[^>]*$',
  );
  static final _commentPattern = RegExp(r'<!--[\s\S]*?-->');
  static final _metaBlockPattern = RegExp(
    r'<(state|data|computed)\b[^>]*>[\s\S]*?</\1>|<(state|data|computed)\b[^>]*/?>',
    caseSensitive: false,
  );

  /// 优先返回 `<fallback>`；若缺失，则从 `title` 与已解析节点合成可读 Markdown，
  /// 仍无节点时对原始内容剥离协议标签与 `{expr}` 表达式提取自然语言。
  static String extractReadableMarkdown(UiDocument doc) {
    final explicit = doc.fallback.trim();
    if (explicit.isNotEmpty) return explicit;

    final lines = <String>[];
    final title = doc.title?.trim();
    if (title != null && title.isNotEmpty) {
      lines.add('**$title**');
    }

    for (final node in doc.children) {
      _collectNodeText(node, lines);
    }
    if (lines.isNotEmpty) {
      return _normalizeParagraphs(lines.join('\n\n'));
    }

    return stripRawProtocolMarkup(doc.rawSource);
  }

  /// 从原始 `<phase-ui>...</phase-ui>` 源码中剥离标签与表达式，提取可读自然语言正文。
  static String stripRawProtocolMarkup(String rawSource) {
    if (rawSource.trim().isEmpty) return '';
    // 优先提取 <fallback>...</fallback>
    final fallbackMatch = RegExp(
      r'<fallback\b[^>]*>([\s\S]*?)</fallback>',
      caseSensitive: false,
    ).firstMatch(rawSource);
    if (fallbackMatch != null) {
      final fb = fallbackMatch.group(1)?.trim() ?? '';
      if (fb.isNotEmpty) return fb;
    }

    var text = rawSource
        .replaceAll(_commentPattern, ' ')
        .replaceAll(_metaBlockPattern, ' ')
        .replaceAll(_xmlTagPattern, '\n')
        .replaceAll(_unclosedTagTailPattern, '')
        .replaceAll(_exprPattern, '');
    text = text
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
    final cleanedLines = <String>[];
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      // 跳过纯符号残留行（如孤立的 `:`、`/`、`{`、`}`）
      if (RegExp(r'^[\s\{\}\[\]\(\),;:/\\\-=*_]+$').hasMatch(line)) continue;
      cleanedLines.add(line);
    }
    return _normalizeParagraphs(cleanedLines.join('\n'));
  }

  static void _collectNodeText(UiNode node, List<String> lines) {
    switch (node.type) {
      case 'Text' || 'Markdown':
        final raw =
            node.literalString('value') ??
            node.literalString('text') ??
            node.textContent;
        final cleaned = _cleanLiteral(raw);
        if (cleaned.isNotEmpty) lines.add(cleaned);
      case 'Stat':
        final label = _cleanLiteral(node.literalString('label'));
        final value = _cleanLiteral(node.literalString('value'));
        final unit = _cleanLiteral(node.literalString('unit'));
        if (label.isNotEmpty && value.isNotEmpty) {
          lines.add('- $label：$value$unit');
        } else if (label.isNotEmpty) {
          lines.add('- $label');
        }
      case 'KeyValue':
        final label = _cleanLiteral(
          node.literalString('label') ?? node.literalString('key'),
        );
        final value = _cleanLiteral(node.literalString('value'));
        if (label.isNotEmpty && value.isNotEmpty) {
          lines.add('- $label：$value');
        }
      case 'Badge':
        final text = _cleanLiteral(
          node.literalString('label') ??
              node.literalString('value') ??
              node.textContent,
        );
        if (text.isNotEmpty) lines.add(text);
      default:
        final text = _cleanLiteral(node.textContent);
        if (text.isNotEmpty) lines.add(text);
        for (final child in node.children) {
          _collectNodeText(child, lines);
        }
    }
  }

  static String _cleanLiteral(String? raw) {
    if (raw == null) return '';
    return raw
        .replaceAll(_exprPattern, '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _normalizeParagraphs(String text) =>
      text.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}
