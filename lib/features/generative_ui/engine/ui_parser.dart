import 'dart:convert';

import '../../../data/models/message_part.dart';
import '../models/ui_document.dart';
import '../models/ui_node.dart';
import 'ui_component_registry.dart';
import 'ui_limits.dart';

/// 声明式 `<phase-ui>...</phase-ui>` 解析器与增量流式内容分片器。
///
/// 职责边界：
/// - 输入：助手原始正文文本流（含 Markdown 与零个或多个 `<phase-ui>` 块）。
/// - 输出：有序的 `TextPart` / `GeneratedUiPart` 列表，或单个块的 `UiDocument` AST。
/// - 约束：严禁解析 Markdown 围栏代码块与行内反引号中的 `<phase-ui>` 标记；
///   支持 SSE 分片切断任意字符与未闭合时的渐进构树。
abstract final class UiParser {
  static const openTagPrefix = '<phase-ui';
  static const closeTag = '</phase-ui>';

  /// 将完整或流式助手正文切分为 `TextPart` 与 `GeneratedUiPart` 序列。
  ///
  /// [isStreaming] 为 true 时，末尾未闭合的 `<phase-ui>` 产出 `streaming` 状态；
  /// 末尾若正在输出 `<phase-ui` 前缀残片则暂缓吐出，防止标签在正文闪烁。
  /// [stopReason] 非空表示流中途手动停止（`cancelled`）或异常中断（`incomplete`）。
  static List<MessagePart> splitContentParts(
    String rawText, {
    required String basePartId,
    bool isStreaming = false,
    GeneratedUiStatus? incompleteStatus,
  }) {
    if (rawText.isEmpty) return const [];
    final parts = <MessagePart>[];
    final textBuf = StringBuffer();
    var uiIndex = 0;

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

      // 2. 行内代码反引号状态跟踪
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

      // 3. 仅在非代码正文中识别 `<phase-ui`
      if (inlineBackticks == 0 && rawText.codeUnitAt(pos) == 60 /* < */ ) {
        final remaining = rawText.substring(pos);
        if (isStreaming &&
            remaining.length < openTagPrefix.length &&
            openTagPrefix.startsWith(remaining)) {
          // 流式尾部疑似半截 `<phase-ui` 起始标记，暂缓输出避免闪烁
          break;
        }
        if (remaining.startsWith(openTagPrefix) &&
            (remaining.length == openTagPrefix.length ||
                _isTagDelimiter(remaining.codeUnitAt(openTagPrefix.length)))) {
          final openTagEnd = _findOpenTagEnd(rawText, pos);
          if (openTagEnd == -1) {
            // 起始标签尚未闭合：流式态占位等待；终态亦封装为未完成块，绝不回落 textBuf 暴露原始协议源码。
            flushText();
            final blockId = '${basePartId}_ui_${uiIndex++}';
            parts.add(
              GeneratedUiPart(
                uiId: 'ui_${uiIndex - 1}',
                blockId: blockId,
                rawSource: remaining,
                status: isStreaming
                    ? GeneratedUiStatus.streaming
                    : (incompleteStatus ?? GeneratedUiStatus.incomplete),
                partId: blockId,
              ),
            );
            return parts;
          } else {
            flushText();
            final closeIdx = _findCloseTag(rawText, openTagEnd + 1);
            final blockId = '${basePartId}_ui_${uiIndex++}';
            if (closeIdx != -1) {
              final rawBlock = rawText.substring(
                pos,
                closeIdx + closeTag.length,
              );
              final doc = parseDocument(
                rawBlock,
                fallbackId: 'ui_${uiIndex - 1}',
              );
              parts.add(
                _partFromDocument(doc, blockId: blockId, isComplete: true),
              );
              pos = closeIdx + closeTag.length;
              atLineStart = false;
              continue;
            } else {
              final partial = rawText.substring(pos);
              final doc = parseDocument(
                partial,
                fallbackId: 'ui_${uiIndex - 1}',
                allowIncomplete: true,
              );
              final status = isStreaming
                  ? GeneratedUiStatus.streaming
                  : (incompleteStatus ?? GeneratedUiStatus.incomplete);
              parts.add(
                GeneratedUiPart(
                  uiId: doc.id,
                  blockId: blockId,
                  protocolVersion: doc.version,
                  revision: doc.revision,
                  baseRevision: doc.baseRevision,
                  form: doc.form.name,
                  title: doc.title,
                  summary: doc.fallback,
                  rawSource: partial,
                  status: status,
                  nodeCount: doc.nodeCount,
                  partId: blockId,
                ),
              );
              return parts;
            }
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

  /// 解析单个 `<phase-ui>...</phase-ui>` 文档为类型化 [UiDocument] AST。
  static UiDocument parseDocument(
    String rawSource, {
    String fallbackId = 'ui',
    bool allowIncomplete = false,
  }) {
    final trimmed = rawSource.trim();
    final byteLen = utf8.encode(trimmed).length;
    if (byteLen > UiResourceLimits.maxBlockBytes) {
      return UiDocument(
        version: UiResourceLimits.currentProtocolVersion,
        id: fallbackId,
        form: UiForm.card,
        rawSource: rawSource,
        fallback: _extractFallbackRaw(trimmed),
        fatalError: '界面描述超出大小上限（${UiResourceLimits.maxBlockBytes ~/ 1024} KB）',
        isComplete: !allowIncomplete,
      );
    }

    final start = trimmed.indexOf(openTagPrefix);
    if (start == -1) {
      return UiDocument(
        version: UiResourceLimits.currentProtocolVersion,
        id: fallbackId,
        form: UiForm.card,
        rawSource: rawSource,
        fallback: _extractFallbackRaw(trimmed),
        fatalError: '未找到 <phase-ui> 起始标记',
        isComplete: false,
      );
    }

    final openEnd = _findOpenTagEnd(trimmed, start);
    if (openEnd == -1) {
      return UiDocument(
        version: UiResourceLimits.currentProtocolVersion,
        id: fallbackId,
        form: UiForm.card,
        rawSource: rawSource,
        isComplete: false,
        fatalError: allowIncomplete ? null : '起始标签未闭合',
      );
    }

    final headerAttrStr = trimmed
        .substring(start + openTagPrefix.length, openEnd)
        .trim();
    final headerAttrs = _parseAttributes(headerAttrStr);
    final version = _asInt(headerAttrs['version']) ?? 1;
    final id = _asString(headerAttrs['id'])?.trim().isNotEmpty == true
        ? _asString(headerAttrs['id'])!.trim()
        : fallbackId;
    final title = _asString(headerAttrs['title'])?.trim();
    final rawForm = _asString(headerAttrs['form']);
    final form = uiFormFromName(
      rawForm,
      fallback: (title == null || title.isEmpty) ? UiForm.panel : UiForm.card,
    );
    final revision = (_asInt(headerAttrs['revision']) ?? 1).clamp(1, 999);
    final baseRevision = _asInt(headerAttrs['baseRevision']);

    final closeIdx = _findCloseTag(trimmed, openEnd + 1);
    final isComplete = closeIdx != -1;
    final inner = isComplete
        ? trimmed.substring(openEnd + 1, closeIdx)
        : trimmed.substring(openEnd + 1);

    if (version > UiResourceLimits.currentProtocolVersion || version < 1) {
      return UiDocument(
        version: version,
        id: id,
        form: form,
        title: title,
        revision: revision,
        baseRevision: baseRevision,
        rawSource: rawSource,
        fallback: _extractFallbackRaw(inner),
        unsupportedVersion: true,
        isComplete: isComplete,
        fatalError: '协议 v$version 不受当前版本支持',
      );
    }

    final diagnostics = <UiDiagnostic>[];
    final bodyParser = _XmlBodyParser(
      inner,
      allowIncomplete: allowIncomplete,
      diagnostics: diagnostics,
    );
    final rawChildren = bodyParser.parseChildren(pathPrefix: id, depth: 0);

    final states = <UiStateDecl>[];
    final dataSources = <UiDataDecl>[];
    final computeds = <UiComputedDecl>[];
    final uiChildren = <UiNode>[];
    var fallbackText = '';

    for (final node in rawChildren) {
      switch (node.type.toLowerCase()) {
        case 'state':
          if (states.length < UiResourceLimits.maxStateEntries) {
            final decl = _buildStateDecl(node);
            if (decl != null) states.add(decl);
          } else {
            diagnostics.add(
              const UiDiagnostic(
                severity: UiDiagnosticSeverity.warning,
                message: '状态变量数量超出上限，后续声明已忽略',
                code: 'state_limit',
              ),
            );
          }
        case 'data':
          final decl = _buildDataDecl(node);
          if (decl != null) dataSources.add(decl);
        case 'computed':
          final decl = _buildComputedDecl(node);
          if (decl != null) computeds.add(decl);
        case 'fallback':
          fallbackText = (node.textContent ?? '').trim();
        default:
          uiChildren.add(node);
      }
    }

    if (fallbackText.isEmpty) {
      fallbackText = _extractFallbackRaw(inner);
    }

    return UiDocument(
      version: version,
      id: id,
      form: form,
      title: title,
      revision: revision,
      baseRevision: baseRevision,
      states: states,
      dataSources: dataSources,
      computeds: computeds,
      children: uiChildren,
      fallback: fallbackText,
      diagnostics: diagnostics,
      rawSource: rawSource,
      nodeCount: bodyParser.nodeCount,
      isComplete: isComplete,
      fatalError: (!isComplete && !allowIncomplete) ? '界面描述未闭合' : null,
    );
  }

  static GeneratedUiPart _partFromDocument(
    UiDocument doc, {
    required String blockId,
    required bool isComplete,
  }) {
    final status = doc.unsupportedVersion
        ? GeneratedUiStatus.unsupportedVersion
        : doc.fatalError != null
        ? GeneratedUiStatus.invalid
        : isComplete
        ? GeneratedUiStatus.ready
        : GeneratedUiStatus.streaming;
    return GeneratedUiPart(
      uiId: doc.id,
      blockId: blockId,
      protocolVersion: doc.version,
      revision: doc.revision,
      baseRevision: doc.baseRevision,
      form: doc.form.name,
      title: doc.title,
      summary: doc.fallback,
      rawSource: doc.rawSource,
      status: status,
      nodeCount: doc.nodeCount,
      partId: blockId,
      errorMessage: doc.fatalError,
    );
  }

  static UiStateDecl? _buildStateDecl(UiNode node) {
    final name = node.literalString('name')?.trim();
    if (name == null || name.isEmpty) return null;
    final rawInitial = node.attr('initial');
    final initial = switch (rawInitial) {
      UiLiteralValue(:final value) => _parseTypedLiteral(
        value,
        node.literalString('type'),
      ),
      UiExprValue(:final expr) => _parseTypedLiteral(
        expr,
        node.literalString('type'),
      ),
      _ => null,
    };
    final type = uiStateTypeFromName(node.literalString('type'), initial);
    final optionsRaw = node.literalString('options');
    final options = optionsRaw == null || optionsRaw.isEmpty
        ? const <String>[]
        : optionsRaw
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
    return UiStateDecl(
      name: name,
      type: type,
      initial: _coerceInitial(type, initial),
      min: node.literalNum('min'),
      max: node.literalNum('max'),
      step: node.literalNum('step'),
      options: options,
      perceive: node.literalString('perceive')?.trim(),
      unit: node.literalString('unit')?.trim(),
      requiredField: node.literalBool('required'),
      pattern: node.literalString('pattern'),
      validationMessage: node.literalString('validationMessage'),
      isNew: node.literalBool('isNew'),
    );
  }

  static UiDataDecl? _buildDataDecl(UiNode node) {
    final name = node.literalString('name')?.trim();
    final source = node.literalString('source')?.trim();
    if (name == null || name.isEmpty || source == null || source.isEmpty) {
      return null;
    }
    return UiDataDecl(
      name: name,
      source: source,
      field: node.literalString('field')?.trim(),
    );
  }

  static UiComputedDecl? _buildComputedDecl(UiNode node) {
    final name = node.literalString('name')?.trim();
    final exprAttr = node.attr('expr') ?? node.attr('value');
    final expr = switch (exprAttr) {
      UiExprValue(:final expr) => expr,
      UiLiteralValue(:final value) => value?.toString(),
      _ => node.textContent?.trim(),
    };
    if (name == null || name.isEmpty || expr == null || expr.trim().isEmpty) {
      return null;
    }
    return UiComputedDecl(
      name: name,
      expr: expr.trim(),
      label: node.literalString('label')?.trim(),
      unit: node.literalString('unit')?.trim(),
      perceive: node.literalString('perceive')?.trim(),
    );
  }

  static Object? _parseTypedLiteral(Object? raw, String? typeHint) {
    if (raw == null) return null;
    if (raw is! String) return raw;
    final t = raw.trim();
    if (typeHint == 'string' || typeHint == 'text' || typeHint == 'enum') {
      return raw;
    }
    if (t == 'true') return true;
    if (t == 'false') return false;
    if ((t.startsWith('[') && t.endsWith(']')) ||
        (t.startsWith('{') && t.endsWith('}'))) {
      try {
        return jsonDecode(t);
      } on FormatException {
        return raw;
      }
    }
    final numVal = double.tryParse(t);
    if (numVal != null) return numVal;
    return raw;
  }

  static Object? _coerceInitial(UiStateType type, Object? value) {
    return switch (type) {
      UiStateType.number =>
        value is num
            ? value.toDouble()
            : (double.tryParse(value?.toString() ?? '') ?? 0.0),
      UiStateType.boolean =>
        value is bool
            ? value
            : (value?.toString().toLowerCase() == 'true' ||
                  value?.toString() == '1'),
      UiStateType.list =>
        value is List
            ? List<Object?>.of(value)
            : (value == null || value.toString().isEmpty
                  ? <Object?>[]
                  : value
                        .toString()
                        .split(',')
                        .map((e) => e.trim())
                        .where((e) => e.isNotEmpty)
                        .toList()),
      UiStateType.object =>
        value is Map
            ? Map<String, Object?>.of(value.cast())
            : <String, Object?>{},
      UiStateType.string => value?.toString() ?? '',
    };
  }

  static String _extractFallbackRaw(String src) {
    final m = RegExp(
      r'<fallback[^>]*>([\s\S]*?)</fallback>',
      caseSensitive: false,
    ).firstMatch(src);
    return m?.group(1)?.trim() ?? '';
  }

  static String? _matchFenceAt(String src, int pos) {
    var i = pos;
    var spaces = 0;
    while (i < src.length && src.codeUnitAt(i) == 32 && spaces < 3) {
      i++;
      spaces++;
    }
    if (i + 2 >= src.length) return null;
    final c = src.codeUnitAt(i);
    if (c != 96 && c != 126) return null; // ` or ~
    var len = 0;
    while (i + len < src.length && src.codeUnitAt(i + len) == c) {
      len++;
    }
    if (len < 3) return null;
    return src.substring(i, i + len);
  }

  static bool _isTagDelimiter(int codeUnit) =>
      codeUnit == 32 ||
      codeUnit == 9 ||
      codeUnit == 10 ||
      codeUnit == 13 ||
      codeUnit == 62 ||
      codeUnit == 47;

  static int _findOpenTagEnd(String src, int start) {
    var i = start + openTagPrefix.length;
    String? closingQuote;
    var braceDepth = 0;
    while (i < src.length) {
      final ch = src[i];
      if (closingQuote != null) {
        if (ch == r'\' && i + 1 < src.length) {
          i += 2;
          continue;
        }
        if (ch == closingQuote) closingQuote = null;
      } else {
        final close = _closingQuoteFor(ch);
        if (close != null) {
          closingQuote = close;
        } else if (ch == '`' && braceDepth > 0) {
          i = _skipTemplateLiteral(src, i);
        } else if (ch == '{') {
          braceDepth++;
        } else if (ch == '}' && braceDepth > 0) {
          braceDepth--;
        } else if (ch == '>' && braceDepth == 0) {
          return i;
        }
      }
      i++;
    }
    return -1;
  }

  static int _findCloseTag(String src, int from) => src.indexOf(closeTag, from);

  static Map<String, UiAttrValue> _parseAttributes(
    String raw, {
    String tag = '',
  }) {
    final attrs = <String, UiAttrValue>{};
    var i = 0;
    while (i < raw.length) {
      while (i < raw.length && _isWs(raw.codeUnitAt(i))) {
        i++;
      }
      if (i >= raw.length || raw[i] == '/') break;
      final nameStart = i;
      while (i < raw.length &&
          !_isWs(raw.codeUnitAt(i)) &&
          raw[i] != '=' &&
          raw[i] != '/' &&
          raw[i] != '>') {
        i++;
      }
      final name = raw.substring(nameStart, i).trim();
      if (name.isEmpty) {
        i++;
        continue;
      }
      while (i < raw.length && _isWs(raw.codeUnitAt(i))) {
        i++;
      }
      if (i >= raw.length || raw[i] != '=') {
        // 布尔简写属性（如 `sortable`）
        attrs[name] = const UiLiteralValue(true);
        continue;
      }
      i++; // skip =
      while (i < raw.length && _isWs(raw.codeUnitAt(i))) {
        i++;
      }
      if (i >= raw.length) break;
      final ch = raw[i];
      final closingQuote = _closingQuoteFor(ch);
      if (closingQuote != null) {
        // TeX 分组与模板插值共用大括号。静态公式、初值按原文读取，动态公式用 value={expr}。
        // 动作的目标字段可能在后面才绑定到 Math，等整棵树解析完再决定是否插值。
        final literal = switch (tag) {
          'math' => name == 'value' || name == 'tex' || name == 'expr',
          'state' => name == 'initial',
          'button' || 'action' => name == 'value',
          _ => false,
        };
        i++;
        final buf = StringBuffer();
        while (i < raw.length && raw[i] != closingQuote) {
          if (raw[i] == r'\' && i + 1 < raw.length) {
            final nxt = raw[i + 1];
            if (nxt == closingQuote || nxt == ch || nxt == r'\') {
              // 双反斜杠可表示矩阵换行，成对消费，避免尾部第二个反斜杠吞掉结束引号。
              if (literal && nxt == r'\') buf.write(nxt);
              buf.write(nxt);
              i += 2;
              continue;
            }
          }
          buf.write(raw[i++]);
        }
        if (i < raw.length) i++;
        final decoded = _decodeEntities(buf.toString());
        attrs[name] = literal
            ? UiLiteralValue(decoded)
            : _parseStringAttr(decoded);
      } else if (ch == '{') {
        final end = _findMatchingBrace(raw, i);
        if (end == -1) break;
        final expr = raw.substring(i + 1, end).trim();
        i = end + 1;
        attrs[name] = _parseBraceAttr(expr);
      } else {
        final valStart = i;
        while (i < raw.length &&
            !_isWs(raw.codeUnitAt(i)) &&
            raw[i] != '/' &&
            raw[i] != '>') {
          i++;
        }
        attrs[name] = UiLiteralValue(raw.substring(valStart, i));
      }
    }
    return attrs;
  }

  /// 将包含 `{expr}` 模板插值的纯文本解析为 [UiAttrValue]，供 `#text` 正文安全求值。
  static UiAttrValue parseTemplateAttr(String value) => _parseStringAttr(value);

  static UiAttrValue _parseStringAttr(String value) {
    if (!value.contains('{') || !value.contains('}')) {
      return UiLiteralValue(value);
    }
    final trimmed = value.trim();
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map || decoded is List) {
          return UiLiteralValue(decoded);
        }
      } on FormatException {
        // 并非合法 JSON 字面量，按模板插值继续解析
      }
    }
    final parts = <UiTemplatePart>[];
    var i = 0;
    final buf = StringBuffer();
    var hasExpr = false;
    while (i < value.length) {
      if (value[i] == '{') {
        final end = _findMatchingBrace(value, i);
        if (end != -1) {
          final expr = value.substring(i + 1, end).trim();
          if (expr.isNotEmpty) {
            if (buf.isNotEmpty) {
              parts.add(UiTemplateText(buf.toString()));
              buf.clear();
            }
            parts.add(UiTemplateExpr(expr));
            hasExpr = true;
            i = end + 1;
            continue;
          }
        }
      }
      buf.write(value[i++]);
    }
    if (!hasExpr) return UiLiteralValue(value);
    if (buf.isNotEmpty) parts.add(UiTemplateText(buf.toString()));
    if (parts.length == 1 && parts.first is UiTemplateExpr) {
      return UiExprValue((parts.first as UiTemplateExpr).expr);
    }
    return UiTemplateValue(parts);
  }

  static UiAttrValue _parseBraceAttr(String expr) {
    if (expr == 'true') return const UiLiteralValue(true);
    if (expr == 'false') return const UiLiteralValue(false);
    final numVal = double.tryParse(expr);
    if (numVal != null) return UiLiteralValue(numVal);
    return UiExprValue(expr);
  }

  static int _findMatchingBrace(String src, int openIdx) {
    var depth = 0;
    String? closingQuote;
    for (var i = openIdx; i < src.length; i++) {
      final c = src[i];
      if (closingQuote != null) {
        if (c == r'\' && i + 1 < src.length) {
          i++;
          continue;
        }
        if (c == closingQuote) closingQuote = null;
      } else {
        final close = _closingQuoteFor(c);
        if (close != null) {
          closingQuote = close;
        } else if (c == '`') {
          i = _skipTemplateLiteral(src, i);
        } else if (c == '{') {
          depth++;
        } else if (c == '}') {
          depth--;
          if (depth == 0) return i;
        }
      }
    }
    return -1;
  }

  /// 跳过表达式内的反引号模板字符串 `` `...${expr}...` ``，返回闭合反引号下标。
  static int _skipTemplateLiteral(String src, int start) {
    var i = start + 1;
    while (i < src.length) {
      final c = src[i];
      if (c == r'\' && i + 1 < src.length) {
        i += 2;
        continue;
      }
      if (c == '`') return i;
      if (c == r'$' && i + 1 < src.length && src[i + 1] == '{') {
        final closeBrace = _findMatchingBrace(src, i + 1);
        if (closeBrace == -1) return src.length - 1;
        i = closeBrace + 1;
        continue;
      }
      i++;
    }
    return src.length - 1;
  }

  /// 兼容 ASCII 引号与模型在中文语境下偶发输出的配对弯引号，防止属性值在空白处被截断为脏裸值。
  static String? _closingQuoteFor(String ch) => switch (ch) {
    '"' => '"',
    "'" => "'",
    '“' => '”',
    '‘' => '’',
    _ => null,
  };

  static bool _isWs(int c) => c == 32 || c == 9 || c == 10 || c == 13;

  static String _decodeEntities(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');

  static int? _asInt(UiAttrValue? v) {
    if (v is UiLiteralValue) {
      if (v.value is num) return (v.value as num).toInt();
      if (v.value is String) return int.tryParse((v.value as String).trim());
    }
    return null;
  }

  static String? _asString(UiAttrValue? v) {
    if (v is UiLiteralValue) return v.value?.toString();
    return null;
  }
}

class _XmlBodyParser {
  _XmlBodyParser(
    this.src, {
    required this.allowIncomplete,
    required this.diagnostics,
  });

  final String src;
  final bool allowIncomplete;
  final List<UiDiagnostic> diagnostics;
  int _pos = 0;
  int nodeCount = 0;

  final _mathBindings = <String>{};
  final _actionAttrs = <Map<String, UiAttrValue>>[];

  List<UiNode> parseChildren({
    required String pathPrefix,
    required int depth,
    String? stopTag,
  }) {
    final result = _parseChildrenWithStatus(
      pathPrefix: pathPrefix,
      depth: depth,
      stopTag: stopTag,
    );
    for (final attrs in _actionAttrs) {
      final target = UiParser._asString(attrs['target'] ?? attrs['bind']);
      final kind = UiParser._asString(attrs['action'] ?? attrs['kind']);
      if (_mathBindings.contains(target) && (kind == null || kind == 'set')) {
        continue;
      }
      final value = attrs['value'];
      if (value case UiLiteralValue(value: final String text)) {
        attrs['value'] = UiParser._parseStringAttr(
          text.replaceAll(r'\\', r'\'),
        );
      }
    }
    return result.nodes;
  }

  ({List<UiNode> nodes, bool matchedStopTag}) _parseChildrenWithStatus({
    required String pathPrefix,
    required int depth,
    String? stopTag,
  }) {
    final nodes = <UiNode>[];
    var childIndex = 0;

    while (_pos < src.length) {
      _skipWsAndComments();
      if (_pos >= src.length) break;

      if (src[_pos] != '<') {
        final nextTag = src.indexOf('<', _pos);
        final rawText = nextTag == -1
            ? src.substring(_pos)
            : src.substring(_pos, nextTag);
        _pos = nextTag == -1 ? src.length : nextTag;
        final trimmed = UiParser._decodeEntities(rawText).trim();
        if (trimmed.isNotEmpty && stopTag != null) {
          // 文本内容归属于父节点（由上层读取）
          nodes.add(
            UiNode(
              key: '$pathPrefix#text_${childIndex++}',
              type: '#text',
              textContent: trimmed,
            ),
          );
        }
        continue;
      }

      // 注释 `<!-- ... -->`
      if (src.startsWith('<!--', _pos)) {
        final end = src.indexOf('-->', _pos + 4);
        _pos = end == -1 ? src.length : end + 3;
        continue;
      }

      // 闭合标签 `</Tag>`
      if (_pos + 1 < src.length && src[_pos + 1] == '/') {
        final end = src.indexOf('>', _pos + 2);
        if (end == -1) {
          _pos = src.length;
          break;
        }
        final closingName = src.substring(_pos + 2, end).trim();
        if (stopTag != null &&
            closingName.toLowerCase() == stopTag.toLowerCase()) {
          _pos = end + 1;
          return (nodes: nodes, matchedStopTag: true);
        }
        // 不匹配的闭合标签：消费并记录警告
        _pos = end + 1;
        diagnostics.add(
          UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '忽略多余闭合标签 </$closingName>',
            code: 'stray_close_tag',
          ),
        );
        continue;
      }

      // 起始标签 `<Tag ...>`
      final tagStart = _pos;
      _pos++; // skip <
      final nameStart = _pos;
      while (_pos < src.length && _isTagNameChar(src.codeUnitAt(_pos))) {
        _pos++;
      }
      final tagName = src.substring(nameStart, _pos);
      if (tagName.isEmpty) {
        continue;
      }

      final tagEnd = _findTagClose(_pos);
      if (tagEnd == -1) {
        if (!allowIncomplete) {
          diagnostics.add(
            UiDiagnostic(
              severity: UiDiagnosticSeverity.warning,
              message: '标签 <$tagName> 未闭合',
              code: 'unclosed_tag',
            ),
          );
        }
        _pos = src.length;
        break;
      }

      final selfClosing = tagEnd > _pos && src[tagEnd - 1] == '/';
      final attrStr = src.substring(_pos, selfClosing ? tagEnd - 1 : tagEnd);
      final tag = tagName.toLowerCase();
      final attrs = UiParser._parseAttributes(attrStr, tag: tag);
      if (tag == 'math') {
        final formula = attrs['tex'] ?? attrs['value'] ?? attrs['expr'];
        if (formula case UiExprValue(:final expr)) _mathBindings.add(expr);
      } else if (tag == 'button' || tag == 'action') {
        _actionAttrs.add(attrs);
      }
      _pos = tagEnd + 1;

      if (nodeCount >= UiResourceLimits.maxNodes) {
        diagnostics.add(
          const UiDiagnostic(
            severity: UiDiagnosticSeverity.warning,
            message: '组件节点数量超出上限，已截断',
            code: 'node_limit',
          ),
        );
        _pos = src.length;
        break;
      }

      final explicitKey = UiParser._asString(attrs['key'] ?? attrs['id']);
      final key = (explicitKey != null && explicitKey.isNotEmpty)
          ? '$pathPrefix/$explicitKey'
          : '$pathPrefix/${tagName}_${childIndex++}';
      final spec = UiComponentRegistry.lookup(tagName);
      final isMetaTag = const {
        'state',
        'data',
        'computed',
        'fallback',
      }.contains(tagName.toLowerCase());
      if (!isMetaTag) nodeCount++;

      List<UiNode> children = const [];
      String? textContent;
      var closed = selfClosing;

      if (!selfClosing) {
        if (tagName.toLowerCase() == 'fallback' ||
            tagName.toLowerCase() == 'code' ||
            tagName.toLowerCase() == 'markdown' ||
            tagName.toLowerCase() == 'math') {
          final closePattern = '</$tagName>';
          final ci = _indexOfIgnoreCase(src, closePattern, _pos);
          if (ci != -1) {
            textContent = UiParser._decodeEntities(src.substring(_pos, ci))
                .trim();
            _pos = ci + closePattern.length;
            closed = true;
          } else {
            textContent = UiParser._decodeEntities(src.substring(_pos)).trim();
            _pos = src.length;
            closed = false;
          }
        } else if (depth < UiResourceLimits.maxTreeDepth) {
          final parsedKids = _parseChildrenWithStatus(
            pathPrefix: key,
            depth: depth + 1,
            stopTag: tagName,
          );
          final textParts = <String>[];
          final elemKids = <UiNode>[];
          for (final k in parsedKids.nodes) {
            if (k.type == '#text') {
              if (k.textContent != null) textParts.add(k.textContent!);
            } else {
              elemKids.add(k);
            }
          }
          children = elemKids;
          if (textParts.isNotEmpty) textContent = textParts.join(' ');
          closed = parsedKids.matchedStopTag;
        } else {
          diagnostics.add(
            UiDiagnostic(
              severity: UiDiagnosticSeverity.warning,
              message: '组件嵌套超出最大深度 ${UiResourceLimits.maxTreeDepth}',
              nodeKey: key,
              code: 'depth_limit',
            ),
          );
        }
      }

      nodes.add(
        UiNode(
          key: key,
          type: spec?.name ?? tagName,
          attrs: attrs,
          children: children,
          textContent: textContent,
          sourceOffset: tagStart,
          isInteractive: spec?.isInteractive ?? false,
          isClosed: closed,
        ),
      );
    }

    return (nodes: nodes, matchedStopTag: false);
  }

  void _skipWsAndComments() {
    while (_pos < src.length) {
      if (UiParser._isWs(src.codeUnitAt(_pos))) {
        _pos++;
      } else if (src.startsWith('<!--', _pos)) {
        final end = src.indexOf('-->', _pos + 4);
        _pos = end == -1 ? src.length : end + 3;
      } else {
        break;
      }
    }
  }

  bool _isTagNameChar(int c) =>
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c == 45 ||
      c == 95;

  int _findTagClose(int from) {
    String? closingQuote;
    var braceDepth = 0;
    for (var i = from; i < src.length; i++) {
      final c = src[i];
      if (closingQuote != null) {
        if (c == r'\' && i + 1 < src.length) {
          i++;
          continue;
        }
        if (c == closingQuote) closingQuote = null;
      } else {
        final close = UiParser._closingQuoteFor(c);
        if (close != null) {
          closingQuote = close;
        } else if (c == '`' && braceDepth > 0) {
          i = UiParser._skipTemplateLiteral(src, i);
        } else if (c == '{') {
          braceDepth++;
        } else if (c == '}' && braceDepth > 0) {
          braceDepth--;
        } else if (c == '>' && braceDepth == 0) {
          return i;
        }
      }
    }
    return -1;
  }

  int _indexOfIgnoreCase(String haystack, String needle, int start) {
    final lowerH = haystack.toLowerCase();
    final lowerN = needle.toLowerCase();
    return lowerH.indexOf(lowerN, start);
  }
}
