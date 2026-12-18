import '../../data/models/message_part.dart';
import '../generative_ui/engine/ui_fallback_synthesizer.dart';
import '../generative_ui/engine/ui_parser.dart';

/// 原生可编辑文案块（`<phase-draft>...</phase-draft>`）解析器与助手正文统一分片器。
///
/// 职责边界：
/// - 严格跳过 Markdown 围栏代码块（`` ``` `` / `~~~`）与行内反引号内的示例标记；
/// - 流式阶段暂缓半截 `<phase-draft` 起始标签，避免原始标记闪烁；
/// - 功能关闭或解析异常时优雅降级为纯净可读 Markdown 正文，绝不向用户暴露原始协议标签。
abstract final class WritingBlockParser {
  static const openTagPrefix = '<phase-draft';
  static const closeTag = '</phase-draft>';

  /// 统一拆分助手正文中的 `<phase-ui>` 与 `<phase-draft>` 块（供 `ModelTurnRunner` 调用）。
  ///
  /// 当某能力关闭时，若模型仍输出对应协议标签，会自动降级提取可读 Markdown/fallback，
  /// 同时 100% 原样保留围栏代码块与行内反引号中的代码示例。
  static List<MessagePart> splitAssistantParts(
    String rawText, {
    required String basePartId,
    required bool generativeUiEnabled,
    required bool writingBlockEnabled,
    bool isStreaming = false,
    GeneratedUiStatus? uiIncompleteStatus,
    WritingBlockStatus? draftIncompleteStatus,
  }) {
    if (rawText.isEmpty) return const [];

    // 1. 先切分 <phase-ui>（即使关闭开关也做安全扫描，避免原始 XML 泄漏到正文）
    final uiStageParts = UiParser.splitContentParts(
      rawText,
      basePartId: basePartId,
      isStreaming: isStreaming,
      incompleteStatus: uiIncompleteStatus,
    );

    final afterUi = <MessagePart>[];
    for (final part in uiStageParts) {
      if (part is GeneratedUiPart && !generativeUiEnabled) {
        if (isStreaming && part.status == GeneratedUiStatus.streaming) {
          // 开关关闭且仍在流式接收未闭合标签时，暂不暴露原始标签
          continue;
        }
        final fallback = part.summary.trim().isNotEmpty
            ? part.summary.trim()
            : UiFallbackSynthesizer.stripRawProtocolMarkup(part.rawSource);
        if (fallback.isNotEmpty) {
          afterUi.add(TextPart(partId: '${part.blockId}_fb', text: fallback));
        }
        continue;
      }
      afterUi.add(part);
    }

    // 2. 再在剩余 TextPart 中切分 <phase-draft>
    final result = <MessagePart>[];
    var draftIndex = 0;
    for (var i = 0; i < afterUi.length; i++) {
      final part = afterUi[i];
      if (part is! TextPart || !part.text.contains('<')) {
        result.add(part);
        continue;
      }
      final split = splitContentParts(
        part.text,
        basePartId: '${basePartId}_d$i',
        initialDraftIndex: draftIndex,
        isStreaming: isStreaming,
        incompleteStatus: draftIncompleteStatus,
        enabled: writingBlockEnabled,
      );
      for (final item in split) {
        if (item is WritingBlockPart) draftIndex++;
        result.add(item);
      }
    }
    return _coalesceAdjacentTextParts(result, basePartId);
  }

  /// 将单段文本切分为 `TextPart` 与 `WritingBlockPart` 序列。
  static List<MessagePart> splitContentParts(
    String rawText, {
    required String basePartId,
    int initialDraftIndex = 0,
    bool isStreaming = false,
    WritingBlockStatus? incompleteStatus,
    bool enabled = true,
  }) {
    if (rawText.isEmpty) return const [];
    final parts = <MessagePart>[];
    final textBuf = StringBuffer();
    var draftIndex = initialDraftIndex;

    void flushText() {
      if (textBuf.isEmpty) return;
      parts.add(
        TextPart(
          partId: '${basePartId}_t_${parts.length}',
          text: textBuf.toString(),
        ),
      );
      textBuf.clear();
    }

    var pos = 0;
    var atLineStart = true;
    String? fenceMarker;
    var inlineBackticks = 0;

    while (pos < rawText.length) {
      // 1. 围栏代码块状态跟踪（行首 ``` 或 ~~~）
      if (atLineStart && inlineBackticks == 0) {
        final fence = _matchFenceAt(rawText, pos);
        if (fence != null) {
          if (fenceMarker == null) {
            fenceMarker = fence;
          } else if (fence[0] == fenceMarker[0] &&
              fence.length >= fenceMarker.length) {
            fenceMarker = null;
          }
          final lineEnd = rawText.indexOf('\n', pos);
          if (lineEnd == -1) {
            textBuf.write(rawText.substring(pos));
            pos = rawText.length;
            break;
          }
          textBuf.write(rawText.substring(pos, lineEnd + 1));
          pos = lineEnd + 1;
          atLineStart = true;
          continue;
        }
      }

      if (fenceMarker != null) {
        final lineEnd = rawText.indexOf('\n', pos);
        if (lineEnd == -1) {
          textBuf.write(rawText.substring(pos));
          pos = rawText.length;
          break;
        }
        textBuf.write(rawText.substring(pos, lineEnd + 1));
        pos = lineEnd + 1;
        atLineStart = true;
        continue;
      }

      // 2. 行内反引号状态跟踪
      if (rawText.codeUnitAt(pos) == 96 /* ` */ ) {
        var count = 0;
        while (pos + count < rawText.length &&
            rawText.codeUnitAt(pos + count) == 96) {
          count++;
        }
        textBuf.write(rawText.substring(pos, pos + count));
        if (inlineBackticks == 0) {
          inlineBackticks = count;
        } else if (inlineBackticks == count) {
          inlineBackticks = 0;
        }
        pos += count;
        atLineStart = false;
        continue;
      }

      // 3. 仅在非代码正文中识别 <phase-draft
      if (inlineBackticks == 0 && rawText.codeUnitAt(pos) == 60 /* < */ ) {
        final remaining = rawText.substring(pos);
        if (isStreaming &&
            remaining.length < openTagPrefix.length &&
            openTagPrefix.startsWith(remaining)) {
          // 暂缓流式末尾半截 `<phase-draft`
          break;
        }
        if (remaining.startsWith(openTagPrefix) &&
            (remaining.length == openTagPrefix.length ||
                _isTagDelimiter(remaining.codeUnitAt(openTagPrefix.length)))) {
          final openTagEnd = _findOpenTagEnd(rawText, pos);
          if (openTagEnd == -1) {
            if (!enabled) {
              // 开关关闭且起始标签未闭合，吞掉残片不泄漏
              break;
            }
            flushText();
            final blockId = '${basePartId}_draft_${draftIndex++}';
            parts.add(
              WritingBlockPart(
                draftId: 'draft_${draftIndex - 1}',
                blockId: blockId,
                content: '',
                rawSource: remaining,
                status: isStreaming
                    ? WritingBlockStatus.streaming
                    : (incompleteStatus ?? WritingBlockStatus.incomplete),
                partId: blockId,
              ),
            );
            return parts;
          }

          final attrStr = rawText
              .substring(pos + openTagPrefix.length, openTagEnd)
              .trim();
          final attrs = _parseAttrs(attrStr);
          final closeIdx = _findCloseTagOutsideCode(rawText, openTagEnd + 1);
          final rawBody = closeIdx != -1
              ? rawText.substring(openTagEnd + 1, closeIdx)
              : rawText.substring(openTagEnd + 1);
          final cleanBody = _stripOuterSingleNewlines(rawBody);

          if (!enabled) {
            // 关闭开关时安全降级为纯净 Markdown 正文（剥离协议标签）
            if (cleanBody.isNotEmpty) {
              if (textBuf.isNotEmpty && !textBuf.toString().endsWith('\n')) {
                textBuf.write('\n\n');
              }
              textBuf.write(cleanBody);
            }
            if (closeIdx != -1) {
              pos = closeIdx + closeTag.length;
              atLineStart = false;
              continue;
            }
            break;
          }

          flushText();
          final idx = draftIndex++;
          final blockId = '${basePartId}_draft_$idx';
          final draftId = (attrs['id']?.trim().isNotEmpty == true)
              ? attrs['id']!.trim()
              : 'draft_$idx';
          final title = (attrs['title'] ?? '').trim();
          final kind = _normalizeKind(attrs['kind']);
          final revision = (int.tryParse(attrs['revision'] ?? '') ?? 1).clamp(
            1,
            999,
          );
          final baseRevision = int.tryParse(
            attrs['base_revision'] ?? attrs['baseRevision'] ?? '',
          );

          if (closeIdx != -1) {
            final rawBlock = rawText.substring(pos, closeIdx + closeTag.length);
            parts.add(
              WritingBlockPart(
                draftId: draftId,
                blockId: blockId,
                title: title,
                kind: kind,
                revision: revision,
                baseRevision: baseRevision,
                content: cleanBody,
                rawSource: rawBlock,
                status: cleanBody.trim().isEmpty
                    ? WritingBlockStatus.invalid
                    : WritingBlockStatus.ready,
                partId: blockId,
              ),
            );
            pos = closeIdx + closeTag.length;
            atLineStart = false;
            continue;
          } else {
            final partial = rawText.substring(pos);
            // 流式期间若末尾正在输出 `</phase-draft` 前缀，暂截去避免正文闪标签
            final bodyForDisplay = isStreaming
                ? _trimTrailingClosePrefix(cleanBody)
                : cleanBody;
            parts.add(
              WritingBlockPart(
                draftId: draftId,
                blockId: blockId,
                title: title,
                kind: kind,
                revision: revision,
                baseRevision: baseRevision,
                content: bodyForDisplay,
                rawSource: partial,
                status: isStreaming
                    ? WritingBlockStatus.streaming
                    : (incompleteStatus ?? WritingBlockStatus.incomplete),
                partId: blockId,
              ),
            );
            return parts;
          }
        }
      }

      final ch = rawText[pos++];
      textBuf.write(ch);
      if (ch == '\n') {
        atLineStart = true;
      } else if (ch != ' ' && ch != '\t' && ch != '>') {
        atLineStart = false;
      }
    }

    flushText();
    return parts;
  }

  static List<MessagePart> _coalesceAdjacentTextParts(
    List<MessagePart> parts,
    String basePartId,
  ) {
    if (parts.length <= 1) return parts;
    final merged = <MessagePart>[];
    for (final part in parts) {
      if (part is TextPart &&
          merged.isNotEmpty &&
          merged.last is TextPart &&
          (merged.last as TextPart).providerData == null &&
          part.providerData == null) {
        final prev = merged.removeLast() as TextPart;
        merged.add(
          TextPart(
            partId: prev.partId ?? '${basePartId}_t_${merged.length}',
            text: '${prev.text}${part.text}',
          ),
        );
      } else {
        merged.add(part);
      }
    }
    return merged;
  }

  static String _normalizeKind(String? raw) =>
      switch (raw?.trim().toLowerCase()) {
        'issue' ||
        'email' ||
        'article' ||
        'reply' ||
        'doc' => raw!.trim().toLowerCase(),
        _ => 'doc',
      };

  static String _stripOuterSingleNewlines(String body) {
    var result = body;
    if (result.startsWith('\r\n')) {
      result = result.substring(2);
    } else if (result.startsWith('\n')) {
      result = result.substring(1);
    }
    if (result.endsWith('\r\n')) {
      result = result.substring(0, result.length - 2);
    } else if (result.endsWith('\n')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  /// 在文案块正文中查找真实闭合标签 `</phase-draft>`，跳过 Markdown 围栏代码块与行内反引号示例。
  static int _findCloseTagOutsideCode(String text, int start) {
    var pos = start;
    var atLineStart = true;
    String? fenceMarker;
    var inlineBackticks = 0;

    while (pos < text.length) {
      if (atLineStart && inlineBackticks == 0) {
        final fence = _matchFenceAt(text, pos);
        if (fence != null) {
          if (fenceMarker == null) {
            fenceMarker = fence;
          } else if (fence[0] == fenceMarker[0] &&
              fence.length >= fenceMarker.length) {
            fenceMarker = null;
          }
          final lineEnd = text.indexOf('\n', pos);
          if (lineEnd == -1) return -1;
          pos = lineEnd + 1;
          atLineStart = true;
          continue;
        }
      }

      if (fenceMarker != null) {
        final lineEnd = text.indexOf('\n', pos);
        if (lineEnd == -1) return -1;
        pos = lineEnd + 1;
        atLineStart = true;
        continue;
      }

      if (text.codeUnitAt(pos) == 96 /* ` */ ) {
        var count = 0;
        while (pos + count < text.length &&
            text.codeUnitAt(pos + count) == 96) {
          count++;
        }
        if (inlineBackticks == 0) {
          inlineBackticks = count;
        } else if (inlineBackticks == count) {
          inlineBackticks = 0;
        }
        pos += count;
        atLineStart = false;
        continue;
      }

      if (inlineBackticks == 0 &&
          text.codeUnitAt(pos) == 60 /* < */ &&
          text.startsWith(closeTag, pos)) {
        return pos;
      }

      final ch = text.codeUnitAt(pos++);
      if (ch == 10 /* \n */ ) {
        atLineStart = true;
      } else if (ch != 32 && ch != 9 && ch != 62 /* ' ', '\t', '>' */ ) {
        atLineStart = false;
      }
    }
    return -1;
  }

  static String _trimTrailingClosePrefix(String text) {
    final lastLt = text.lastIndexOf('<');
    if (lastLt == -1) return text;
    final tail = text.substring(lastLt);
    if (tail.length < closeTag.length && closeTag.startsWith(tail)) {
      return text.substring(0, lastLt);
    }
    return text;
  }

  static String? _matchFenceAt(String src, int pos) {
    var i = pos;
    var spaces = 0;
    while (i < src.length && src[i] == ' ' && spaces < 3) {
      i++;
      spaces++;
    }
    if (i >= src.length) return null;
    final ch = src[i];
    if (ch != '`' && ch != '~') return null;
    var count = 0;
    while (i + count < src.length && src[i + count] == ch) {
      count++;
    }
    if (count < 3) return null;
    return src.substring(i, i + count);
  }

  static bool _isTagDelimiter(int c) =>
      c == 32 || c == 9 || c == 10 || c == 13 || c == 62 || c == 47;

  static int _findOpenTagEnd(String src, int tagStart) {
    String? quote;
    for (var i = tagStart + openTagPrefix.length; i < src.length; i++) {
      final c = src[i];
      if (quote != null) {
        if (c == r'\' && i + 1 < src.length) {
          i++;
          continue;
        }
        if (c == quote) quote = null;
      } else {
        if (c == '"' || c == "'") {
          quote = c;
        } else if (c == '>') {
          return i;
        }
      }
    }
    return -1;
  }

  static Map<String, String> _parseAttrs(String raw) {
    final attrs = <String, String>{};
    final pattern = RegExp(
      r'''([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
    );
    for (final match in pattern.allMatches(raw)) {
      final key = match.group(1);
      final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
      if (key != null) {
        attrs[key] = value
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll('&amp;', '&');
      }
    }
    return attrs;
  }
}
