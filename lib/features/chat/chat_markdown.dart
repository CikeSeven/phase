import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../data/models/attachment.dart';
import 'chat_code_block.dart';
import 'chat_markdown_alert.dart';
import 'chat_markdown_blocks.dart';
import 'chat_markdown_media.dart';
import 'chat_markdown_scroll_view.dart';
import 'chat_markdown_table.dart';

/// 预编译的单次扫描通道：应用生命周期内仅编译一次组合正则与逐项锚定正则，
/// 彻底消除 `gpt_markdown` 默认实现中“每匹配一个元素就重新构造多个 RegExp”的热点。
class _CompiledPass {
  _CompiledPass(this.components)
    : combinedRegex = _compileCombined(components),
      anchoredRegexes = [
        for (final component in components)
          RegExp(
            '^(?:${component.exp.pattern})\$',
            multiLine: component.exp.isMultiLine,
            dotAll: component.exp.isDotAll,
            caseSensitive: component.exp.isCaseSensitive,
          ),
      ];

  final List<MarkdownComponent> components;
  final RegExp combinedRegex;
  final List<RegExp> anchoredRegexes;

  static RegExp _compileCombined(List<MarkdownComponent> components) {
    final pattern = components.map((e) => e.exp.pattern).join('|');
    final caseSensitive = components.every((e) => e.exp.isCaseSensitive);
    return RegExp(
      pattern,
      multiLine: true,
      dotAll: true,
      caseSensitive: caseSensitive,
    );
  }
}

class _SpanCacheKey {
  _SpanCacheKey({
    required this.text,
    required this.brightness,
    required this.primary,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.surfaceContainerLow,
    required this.surfaceContainerLowest,
    required this.surfaceContainerHigh,
    required this.outlineVariant,
    required this.textColor,
    required this.fontSize,
    required this.fontWeightIndex,
    required this.fontStyleIndex,
    required this.textAlignIndex,
    required this.textDirectionIndex,
  }) : hashCode = Object.hash(
         text.length,
         text.hashCode,
         brightness,
         primary,
         onSurface,
         onSurfaceVariant,
         surfaceContainerLow,
         surfaceContainerLowest,
         surfaceContainerHigh,
         outlineVariant,
         textColor,
         fontSize,
         fontWeightIndex,
         fontStyleIndex,
         textAlignIndex,
         textDirectionIndex,
       );

  final String text;
  final Brightness brightness;
  final int primary;
  final int onSurface;
  final int onSurfaceVariant;
  final int surfaceContainerLow;
  final int surfaceContainerLowest;
  final int surfaceContainerHigh;
  final int outlineVariant;
  final int textColor;
  final double? fontSize;
  final int? fontWeightIndex;
  final int? fontStyleIndex;
  final int? textAlignIndex;
  final int textDirectionIndex;

  @override
  final int hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SpanCacheKey &&
          other.hashCode == hashCode &&
          other.brightness == brightness &&
          other.primary == primary &&
          other.onSurface == onSurface &&
          other.onSurfaceVariant == onSurfaceVariant &&
          other.surfaceContainerLow == surfaceContainerLow &&
          other.surfaceContainerLowest == surfaceContainerLowest &&
          other.surfaceContainerHigh == surfaceContainerHigh &&
          other.outlineVariant == outlineVariant &&
          other.textColor == textColor &&
          other.fontSize == fontSize &&
          other.fontWeightIndex == fontWeightIndex &&
          other.fontStyleIndex == fontStyleIndex &&
          other.textAlignIndex == textAlignIndex &&
          other.textDirectionIndex == textDirectionIndex &&
          other.text == text;
}

class _SpanCacheEntry {
  const _SpanCacheEntry(this.spans, this.charCount);

  final List<InlineSpan> spans;
  final int charCount;
}

/// 高性能 Markdown 预编译分发器与有界 LRU `InlineSpan` 缓存。
abstract final class _FastMarkdownEngine {
  static const int _maxCacheEntries = 384;
  static const int _maxCacheChars = 900000;
  static const int _maxCacheableBlockChars = 4000;

  static final List<MarkdownComponent> _rawGlobalComponents = [
    for (final component in MarkdownComponent.globalComponents)
      switch (component) {
        NewLines() => _ParagraphBreak(),
        BlockQuote() => _ChatBlockQuote(),
        UnOrderedList() => _ChatUnorderedList(),
        OrderedList() => _SpacedOrderedList(),
        LatexMathMultiLine() => _ScrollableBlockMath(),
        _ => component,
      },
  ];

  static final List<MarkdownComponent> _rawInlineComponents = [
    ...MarkdownComponent.inlineComponents,
  ];

  static final List<_CompiledPass> _globalPasses = [
    for (final scope in MarkdownScope.values)
      _CompiledPass(
        _rawGlobalComponents
            .where((c) => c.scopes.contains(scope))
            .toList(growable: false),
      ),
  ];

  static final List<_CompiledPass> _inlinePasses = [
    for (final scope in MarkdownScope.values)
      _CompiledPass(
        _rawInlineComponents
            .where((c) => c.scopes.contains(scope))
            .toList(growable: false),
      ),
  ];

  static final _spanCache = <_SpanCacheKey, _SpanCacheEntry>{};
  static int _cachedChars = 0;

  /// O(N) 字符级快检：纯文本段落不含任何行内标记时直接跳过 12 路正则扫描。
  static bool maybeHasInlineMarkdown(String text) {
    final len = text.length;
    for (var i = 0; i < len; i++) {
      final c = text.codeUnitAt(i);
      switch (c) {
        case 0x2A: // *
        case 0x5F: // _
        case 0x7E: // ~
        case 0x60: // `
        case 0x5B: // [
        case 0x3C: // <
        case 0x5C: // \
        case 0x7C: // |
        case 0x40: // @
        case 0x3A: // :
          return true;
        case 0x77: // w
        case 0x57: // W
          if (i + 3 < len &&
              (text.codeUnitAt(i + 1) | 0x20) == 0x77 &&
              (text.codeUnitAt(i + 2) | 0x20) == 0x77 &&
              text.codeUnitAt(i + 3) == 0x2E) {
            return true;
          }
      }
    }
    return false;
  }

  static List<InlineSpan> generateCachedGlobal(
    BuildContext context,
    String text,
    GptMarkdownConfig config,
  ) {
    // 始终读取 Theme 与 GptMarkdownTheme，确保主题切换时 MdWidget 收到依赖通知。
    final theme = Theme.of(context);
    GptMarkdownTheme.of(context);

    // 链接由 _ChatLink 在自身 live BuildContext 上触发打开，不捕获过期上下文，
    // 因此所有 content 级块均可安全跨挂载复用。
    final canCache =
        config.scope == MarkdownScope.content &&
        text.length <= _maxCacheableBlockChars;

    if (!canCache) {
      return generate(context, text, config, includeGlobal: true);
    }

    final colors = theme.colorScheme;
    final style = config.style;
    final key = _SpanCacheKey(
      text: text,
      brightness: theme.brightness,
      primary: colors.primary.toARGB32(),
      onSurface: colors.onSurface.toARGB32(),
      onSurfaceVariant: colors.onSurfaceVariant.toARGB32(),
      surfaceContainerLow: colors.surfaceContainerLow.toARGB32(),
      surfaceContainerLowest: colors.surfaceContainerLowest.toARGB32(),
      surfaceContainerHigh: colors.surfaceContainerHigh.toARGB32(),
      outlineVariant: colors.outlineVariant.toARGB32(),
      textColor: style?.color?.toARGB32() ?? 0,
      fontSize: style?.fontSize,
      fontWeightIndex: style?.fontWeight?.value,
      fontStyleIndex: style?.fontStyle?.index,
      textAlignIndex: config.textAlign?.index,
      textDirectionIndex: config.textDirection.index,
    );

    final cached = _spanCache.remove(key);
    if (cached != null) {
      _spanCache[key] = cached;
      return cached.spans;
    }

    final spans = generate(context, text, config, includeGlobal: true);
    _spanCache[key] = _SpanCacheEntry(spans, text.length);
    _cachedChars += text.length;
    while (_spanCache.length > _maxCacheEntries ||
        _cachedChars > _maxCacheChars) {
      final oldestKey = _spanCache.keys.first;
      final removed = _spanCache.remove(oldestKey);
      if (removed != null) _cachedChars -= removed.charCount;
    }
    return spans;
  }

  static List<InlineSpan> generate(
    BuildContext context,
    String text,
    GptMarkdownConfig config, {
    required bool includeGlobal,
  }) {
    if (text.isEmpty) return const [];
    if (!includeGlobal && !maybeHasInlineMarkdown(text)) {
      return [TextSpan(text: text, style: config.style)];
    }

    final pass = includeGlobal
        ? _globalPasses[config.scope.index]
        : _inlinePasses[config.scope.index];
    final components = pass.components;
    if (components.isEmpty) {
      return [TextSpan(text: text, style: config.style)];
    }

    final spans = <InlineSpan>[];
    final anchored = pass.anchoredRegexes;
    final count = components.length;

    text.splitMapJoin(
      pass.combinedRegex,
      onMatch: (match) {
        final element = match[0] ?? '';
        final hint = _hintComponentIndex(element, includeGlobal, count);
        if (hint != null && anchored[hint].hasMatch(element)) {
          spans.add(components[hint].span(context, element, config));
          return '';
        }
        for (var i = 0; i < count; i++) {
          if (i == hint) continue;
          if (anchored[i].hasMatch(element)) {
            spans.add(components[i].span(context, element, config));
            return '';
          }
        }
        spans.add(TextSpan(text: element, style: config.style));
        return '';
      },
      onNonMatch: (nonMatch) {
        if (nonMatch.isEmpty) return '';
        if (includeGlobal) {
          if (!maybeHasInlineMarkdown(nonMatch)) {
            spans.add(TextSpan(text: nonMatch, style: config.style));
          } else {
            spans.addAll(
              generate(context, nonMatch, config, includeGlobal: false),
            );
          }
        } else {
          spans.add(TextSpan(text: nonMatch, style: config.style));
        }
        return '';
      },
    );
    return spans;
  }

  /// 首字符 O(1) 路由提示：绝大多数块与行内元素一次命中，无需顺序试跑前序正则。
  static int? _hintComponentIndex(
    String element,
    bool includeGlobal,
    int count,
  ) {
    if (element.isEmpty) return null;
    final first = element.codeUnitAt(0);
    if (includeGlobal && count == 12) {
      return switch (first) {
        0x60 => 0, // ` -> CodeBlockMd
        0x5C => 1, // \ -> _ScrollableBlockMath
        0x0A => 2, // \n -> _ParagraphBreak
        0x3E => 3, // > -> _ChatBlockQuote
        0x7C => 4, // | -> TableMd
        0x23 => 5, // # -> HTag
        0x2D || 0x2A || 0x2B => 6, // - * + -> _ChatUnorderedList
        >= 0x30 && <= 0x39 => 7, // 0-9 -> _SpacedOrderedList
        _ => null,
      };
    }
    if (!includeGlobal && count == 12) {
      return switch (first) {
        0x5B => 0, // [ -> ATagMd
        0x21 => 1, // ! -> ImageMd
        0x7C => 3, // | -> TableMd
        0x7E => 4, // ~ -> StrikeMd
        0x2A || 0x5F => 5, // * _ -> BoldMd (then fallback ItalicMd)
        0x3C => 7, // < -> UnderLineMd
        0x5C => 8, // \ -> LatexMath
        0x60 => 10, // ` -> HighlightedText
        _ => null,
      };
    }
    return null;
  }
}

/// 顶层单入口块级组件：让 `GptMarkdown` 仅执行一次总匹配，内部走预编译与 span 缓存。
class _FastGlobalComponent extends MarkdownComponent {
  @override
  final RegExp exp = RegExp(r'[\s\S]+', dotAll: true);

  @override
  bool get inline => false;

  @override
  InlineSpan span(BuildContext context, String text, GptMarkdownConfig config) {
    final spans = _FastMarkdownEngine.generateCachedGlobal(
      context,
      text,
      config,
    );
    return spans.length == 1
        ? spans.first
        : TextSpan(children: spans, style: config.style);
  }
}

/// 顶层单入口行内组件：拦截嵌套组件（标题、列表、表格、引用等）的递归行内解析。
class _FastInlineComponent extends MarkdownComponent {
  @override
  final RegExp exp = RegExp(r'[\s\S]+', dotAll: true);

  @override
  bool get inline => true;

  @override
  InlineSpan span(BuildContext context, String text, GptMarkdownConfig config) {
    final spans = _FastMarkdownEngine.generate(
      context,
      text,
      config,
      includeGlobal: false,
    );
    return spans.length == 1
        ? spans.first
        : TextSpan(children: spans, style: config.style);
  }
}

class _MarkdownThemeEntry {
  const _MarkdownThemeEntry({
    required this.markdownTheme,
    required this.bodyStyle,
    required this.blockConfig,
  });

  final GptMarkdownThemeData markdownTheme;
  final TextStyle bodyStyle;
  final GptMarkdownConfig blockConfig;
}

/// 判断表格单元格等短文本是否可能包含行内 Markdown 语法。
bool markdownTextHasInlineSyntax(String text) =>
    _FastMarkdownEngine.maybeHasInlineMarkdown(text);

/// 聊天 Markdown 渲染组件：针对 Material 3 Expressive 体系深度定制，
/// 支持代码块语法高亮与行号、GitHub 风格 Callout 警告卡片、任务清单复选框、
/// 独立横滚数据表格以及 LaTeX 数学公式。
///
/// 流式与完成态共用同一套顶层原子块布局与固定块间距 [blockGap]，已定稿块零重建复用，
/// 彻底避免流式分块边界迁移或流式结束切换渲染路径引发的高度跳变与文本回缩。
class ChatMarkdown extends StatefulWidget {
  const ChatMarkdown({
    required this.text,
    this.streaming = false,
    this.textColor,
    this.attachments,
    this.workingDirectory,
    this.allowedLocalRoots,
    super.key,
  });

  /// 顶层原子块之间（以及超长消息虚拟化切片之间）统一的垂直间距。
  static const double blockGap = AppSpacing.s;

  final String text;
  final bool streaming;
  final Color? textColor;

  /// 可选覆盖附件索引；省略时自动继承祖先 [ChatMarkdownMediaScope]。
  final Map<String, Attachment>? attachments;

  /// 可选覆盖工作目录；省略时自动继承祖先 [ChatMarkdownMediaScope]。
  final String? workingDirectory;

  /// 可选覆盖允许读取的本地根目录列表；省略时自动继承祖先 [ChatMarkdownMediaScope]。
  final List<String>? allowedLocalRoots;

  @override
  State<ChatMarkdown> createState() => _ChatMarkdownState();
}

class _ChatMarkdownState extends State<ChatMarkdown> {
  static final List<MarkdownComponent> _components = [_FastGlobalComponent()];
  static final List<MarkdownComponent> _inlineComponents = [
    _FastInlineComponent(),
  ];

  static final _fencePattern = RegExp(
    r'(```[\s\S]*?```|``[\s\S]*?``|`[^`\n]*`)',
  );
  static final _blockDollarPattern = RegExp(r'\$\$\s*([\s\S]*?)\s*\$\$');
  static final _inlineDollarPattern = RegExp(
    r'(?<![\$\\])\$(?!\s)([^$\n]+?)(?<![\s\\])\$(?!\$)',
  );

  /// 缓存主题数据与共享块配置，避免每个气泡挂载都构造一整套 `ThemeData.light()/dark()`。
  static final _themeCache =
      <
        (Brightness, int, int, int, int, int, int, String?),
        _MarkdownThemeEntry
      >{};

  /// 缓存带公式文本的预处理结果，滚动复用无需重复扫描正则。
  static final _mathCache = <String, String>{};
  static const int _maxMathCacheEntries = 256;

  late GptMarkdownThemeData _markdownTheme;
  late TextStyle _bodyStyle;
  late GptMarkdownConfig _blockConfig;

  String _lastRawText = '';
  bool _lastRawHasCr = false;
  List<String> _lastBlocks = const [];
  int _lastSettledOffset = 0;
  int _lastSettledBlockCount = 0;

  /// 已定稿原子块的 Widget 缓存：流式与完成态共用同一套块结构，已定稿块零重建。
  final List<({String rawText, Widget widget})> _blockCache = [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateTheme();
  }

  @override
  void didUpdateWidget(ChatMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.textColor != widget.textColor) {
      _updateTheme();
    }
  }

  void _updateTheme() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final qy = context.qy;
    final color = widget.textColor ?? qy.ink;
    final bodyBase = theme.textTheme.bodyLarge!;
    final key = (
      theme.brightness,
      qy.accent.toARGB32(),
      qy.ink.toARGB32(),
      qy.ink2.toARGB32(),
      qy.code.toARGB32(),
      qy.line.toARGB32(),
      color.toARGB32(),
      bodyBase.fontFamily,
    );

    final cached = _themeCache[key];
    if (cached != null) {
      if (!identical(_bodyStyleOrNull, cached.bodyStyle)) {
        _blockCache.clear();
      }
      _markdownTheme = cached.markdownTheme;
      _bodyStyle = cached.bodyStyle;
      _blockConfig = cached.blockConfig;
      return;
    }

    if (_themeCache.length >= 16) _themeCache.clear();

    final bodyStyle = bodyBase.copyWith(
      color: color,
      fontSize: 15,
      height: 24 / 15,
      fontWeight: FontWeight.w400,
    );

    TextStyle serifHeading(double size, double lineHeight) =>
        QiaoyueTypography.serif(
          fontSize: size,
          height: lineHeight,
          fontWeight: FontWeight.w600,
          color: color,
        );

    final markdownTheme = GptMarkdownThemeData(
      brightness: theme.brightness,
      h1: serifHeading(19, 28),
      h2: serifHeading(18, 26),
      h3: serifHeading(17, 26),
      h4: bodyStyle.copyWith(fontSize: 15, fontWeight: FontWeight.w600),
      h5: bodyStyle.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
      h6: bodyStyle.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: qy.ink2,
      ),
      autoAddDividerLineAfterH1: false,
      linkColor: qy.accent,
      linkHoverColor: qy.accent.withValues(alpha: 0.8),
      inlineCode: InlineCodeStyle(
        fontFamily: kGptMarkdownMonoFontFamily,
        fontFamilyPackage: kGptMarkdownFontPackage,
        fontFamilyFallback: QiaoyueTypography.monoFallback,
        fontSizeFactor: 0.86,
        fontWeight: FontWeight.w400,
        color: qy.ink3,
        backgroundColor: qy.code,
        borderWidth: 0,
        borderColor: Colors.transparent,
        borderRadius: const Radius.circular(6),
        padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 2),
      ),
      styleSheet: GptMarkdownStyleSheet(
        heading: const HeadingStyle(
          padding: EdgeInsets.only(top: 14, bottom: 6),
          showDivider: false,
        ),
        link: LinkStyle(
          color: qy.accent,
          hoverColor: qy.accent.withValues(alpha: 0.8),
          decoration: TextDecoration.underline,
          decorationThickness: 1.1,
          fontWeight: FontWeight.w500,
        ),
        blockQuote: BlockQuoteStyle(
          barWidth: 2,
          barColor: qy.thread,
          barRadius: Radius.zero,
          backgroundColor: Colors.transparent,
          padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
          margin: const EdgeInsets.symmetric(vertical: AppSpacing.s),
          textStyle: bodyStyle.copyWith(color: qy.ink2),
        ),
        list: ListStyle(
          indent: AppSpacing.xs,
          gapAfterMarker: AppSpacing.s,
          bulletSize: 5,
          bulletColor: qy.ink2,
          markerTextStyle: bodyStyle.copyWith(
            color: qy.ink2,
            fontWeight: FontWeight.w600,
            fontFeatures: QiaoyueTypography.tabularFeatures,
          ),
        ),
        hr: HrStyle(
          color: colors.outlineVariant,
          thickness: 1,
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.l),
        ),
        latex: const LatexStyle(
          padding: EdgeInsets.all(AppSpacing.m),
          scrollBlockHorizontally: true,
        ),
      ),
    );

    final blockConfig = GptMarkdownConfig(
      style: bodyStyle,
      components: _components,
      inlineComponents: _inlineComponents,
      linkBuilder: _buildLink,
      codeBuilder: _buildCodeBlock,
      tableBuilder: _buildTable,
      imageBuilder: _buildMarkdownImage,
    );

    final entry = _MarkdownThemeEntry(
      markdownTheme: markdownTheme,
      bodyStyle: bodyStyle,
      blockConfig: blockConfig,
    );
    _themeCache[key] = entry;
    _blockCache.clear();
    _markdownTheme = markdownTheme;
    _bodyStyle = bodyStyle;
    _blockConfig = blockConfig;
  }

  TextStyle? _bodyStyleOrNull;

  /// O(tail) 增量拆分顶层原子块：流式单调追加时仅扫描最后一个安全空行之后的尾部文本，
  /// 并与全量 [ChatMarkdownBlocks.splitAtomicBlocks] 保持完全等价。
  List<String> _resolveBlocks(String source) {
    if (identical(source, _lastRawText) || source == _lastRawText) {
      return _lastBlocks;
    }
    if (source.isEmpty) {
      _lastRawText = '';
      _lastRawHasCr = false;
      _lastBlocks = const [];
      _lastSettledOffset = 0;
      _lastSettledBlockCount = 0;
      return _lastBlocks;
    }

    final hasCr = source.contains('\r');
    if (!hasCr &&
        !_lastRawHasCr &&
        _lastSettledOffset > 0 &&
        _lastSettledOffset <= source.length &&
        source.length >= _lastRawText.length &&
        source.startsWith(_lastRawText)) {
      final tail = ChatMarkdownBlocks.splitAtomicBlocksWithBoundary(
        source.substring(_lastSettledOffset),
      );
      final combined = <String>[
        for (var i = 0; i < _lastSettledBlockCount; i++) _lastBlocks[i],
        ...tail.blocks,
      ];
      _lastRawText = source;
      _lastBlocks = combined;
      _lastSettledOffset += tail.settledOffset;
      _lastSettledBlockCount += tail.settledBlockCount;
      return combined;
    }

    final full = ChatMarkdownBlocks.splitAtomicBlocksWithBoundary(source);
    _lastRawText = source;
    _lastRawHasCr = hasCr;
    _lastBlocks = full.blocks;
    _lastSettledOffset = full.settledOffset;
    _lastSettledBlockCount = full.settledBlockCount;
    return full.blocks;
  }

  String _prepareBlockText(String rawBlock, {required bool isLiveTail}) {
    final stabilized = isLiveTail
        ? _stabilizeStreamingBlock(rawBlock)
        : rawBlock;
    return _preprocessMathNotation(stabilized);
  }

  /// 对流式末尾活动块中尚未闭合的表格行做几何稳定化，避免半截表格行先掉出表格按普通段落排版、
  /// 闭合 `|` 到达后再吸回表格造成高度往复跳动；完成态严格按原文展示。
  static String _stabilizeStreamingBlock(String raw) {
    if (!raw.contains('|')) return raw;
    final lines = raw.split('\n');
    if (lines.length < 2) return raw;

    // 从块内找到最后一个表格表头行（处理无空行前置说明文字后直接接表格的场景）。
    var headerIndex = -1;
    for (var i = lines.length - 2; i >= 0; i--) {
      if (_isCompletePipeRow(lines[i])) {
        if (i + 1 < lines.length &&
            (_isTableSeparatorLine(lines[i + 1]) ||
                (i == lines.length - 2 &&
                    _isPartialTableSeparatorLine(lines[i + 1])))) {
          headerIndex = i;
          break;
        }
      }
    }
    if (headerIndex < 0) return raw;

    final cols = _countTableColumns(lines[headerIndex]);
    if (cols <= 0) return raw;

    final sepIndex = headerIndex + 1;
    if (sepIndex == lines.length - 1 &&
        !_isTableSeparatorLine(lines[sepIndex]) &&
        _isPartialTableSeparatorLine(lines[sepIndex])) {
      final paddedSep = '| ${List.filled(cols, '---').join(' | ')} |';
      lines[sepIndex] = paddedSep;
      return lines.join('\n');
    }

    if (!_isTableSeparatorLine(lines[sepIndex])) return raw;

    final lastIndex = lines.length - 1;
    if (lastIndex <= sepIndex) return raw;
    final lastTrimmed = lines[lastIndex].trim();
    if (!lastTrimmed.startsWith('|') || _isCompletePipeRow(lastTrimmed)) {
      return raw;
    }

    // 半截数据行（以 `|` 开头但尚未闭合末尾 `|`）：补齐空单元格与闭合 `|`，让该行直接落在表内。
    final parts = lastTrimmed.split('|');
    final endIndex = lastTrimmed.endsWith('|')
        ? parts.length - 1
        : parts.length;
    final cells = <String>[
      for (var i = 1; i < endIndex; i++)
        parts[i].trim().isEmpty ? ' ' : parts[i].trim(),
    ];
    if (cells.isEmpty) {
      cells.add(' ');
    }
    while (cells.length < cols) {
      cells.add(' ');
    }
    lines[lastIndex] = '| ${cells.join(' | ')} |';
    return lines.join('\n');
  }

  static bool _isCompletePipeRow(String line) {
    final trimmed = line.trim();
    if (trimmed.length < 3 ||
        !trimmed.startsWith('|') ||
        !trimmed.endsWith('|')) {
      return false;
    }
    return _countTableColumns(trimmed) > 0;
  }

  static int _countTableColumns(String line) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('|') || !trimmed.endsWith('|')) return 0;
    final segments = trimmed.split('|');
    var count = 0;
    for (var i = 1; i < segments.length - 1; i++) {
      if (segments[i].trim().isNotEmpty) count++;
    }
    return count;
  }

  static bool _isTableSeparatorLine(String line) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('|') || !trimmed.endsWith('|')) return false;
    final segments = trimmed.split('|');
    var cols = 0;
    for (var i = 1; i < segments.length - 1; i++) {
      final cell = segments[i].trim();
      if (cell.isEmpty) return false;
      var dashes = 0;
      for (var k = 0; k < cell.length; k++) {
        final c = cell.codeUnitAt(k);
        if (c == 0x2D) {
          dashes++;
        } else if (c != 0x3A) {
          return false;
        }
      }
      if (dashes == 0) return false;
      cols++;
    }
    return cols > 0;
  }

  static bool _isPartialTableSeparatorLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('|')) return false;
    for (var i = 0; i < trimmed.length; i++) {
      final c = trimmed.codeUnitAt(i);
      if (c != 0x7C && c != 0x2D && c != 0x3A && c != 0x20 && c != 0x09) {
        return false;
      }
    }
    return true;
  }

  static String _preprocessMathNotation(String text) {
    if (text.isEmpty || !text.contains(r'$')) return text;

    final cached = _mathCache.remove(text);
    if (cached != null) {
      _mathCache[text] = cached;
      return cached;
    }

    // 保护代码块与行内代码，仅对外部正文转换 $$...$$ 与 $...$
    final String result;
    if (!text.contains('`')) {
      result = _convertMath(text);
    } else {
      final buffer = StringBuffer();
      var lastIndex = 0;
      for (final match in _fencePattern.allMatches(text)) {
        if (match.start > lastIndex) {
          buffer.write(_convertMath(text.substring(lastIndex, match.start)));
        }
        buffer.write(match.group(0)!);
        lastIndex = match.end;
      }
      if (lastIndex < text.length) {
        buffer.write(_convertMath(text.substring(lastIndex)));
      }
      result = buffer.toString();
    }

    if (text.length <= 16000) {
      _mathCache[text] = result;
      if (_mathCache.length > _maxMathCacheEntries) {
        _mathCache.remove(_mathCache.keys.first);
      }
    }
    return result;
  }

  static String _convertMath(String segment) {
    if (!segment.contains(r'$')) return segment;
    // 1. 多行/独立块公式: $$...$$ -> \n\[...\]\n
    var result = segment.contains(r'$$')
        ? segment.replaceAllMapped(
            _blockDollarPattern,
            (m) => '\n\\[${m[1]?.trim()}\\]\n',
          )
        : segment;

    // 2. 行内公式: $...$ -> \(...\)
    // 避免误匹配普通货币符号（如 $100 and $200）
    if (result.contains(r'$')) {
      result = result.replaceAllMapped(
        _inlineDollarPattern,
        (m) => '\\(${m[1]}\\)',
      );
    }

    return result;
  }

  Widget _buildSingleGptMarkdown(String data) {
    return GptMarkdown(
      data,
      style: _bodyStyle,
      components: _components,
      inlineComponents: _inlineComponents,
      animation: GptMarkdownAnimation.none,
      isStreaming: false,
      linkBuilder: _buildLink,
      codeBuilder: _buildCodeBlock,
      tableBuilder: _buildTable,
      imageBuilder: _buildMarkdownImage,
    );
  }

  static Widget _buildLink(
    BuildContext context,
    InlineSpan text,
    String url,
    TextStyle style,
  ) => ChatMarkdownLink(span: text, url: url);

  static Widget _buildCodeBlock(
    BuildContext context,
    String language,
    String code,
    bool closed,
  ) => ChatCodeBlock(language: language, code: code, closed: closed);

  static Widget _buildTable(
    BuildContext context,
    List<CustomTableRow> rows,
    TextStyle style,
    GptMarkdownConfig config,
  ) => ChatMarkdownTable(rows: rows, config: config);

  Widget _wrapMediaScope(BuildContext context, Widget child) {
    if (widget.attachments == null &&
        widget.workingDirectory == null &&
        widget.allowedLocalRoots == null) {
      return child;
    }
    final inherited = ChatMarkdownMediaScope.maybeOf(context);
    return ChatMarkdownMediaScope(
      attachments: widget.attachments ?? inherited?.attachments ?? const {},
      workingDirectory: widget.workingDirectory ?? inherited?.workingDirectory,
      allowedLocalRoots:
          widget.allowedLocalRoots ?? inherited?.allowedLocalRoots ?? const [],
      allowAndroidSharedStorage: inherited?.allowAndroidSharedStorage ?? true,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    _bodyStyleOrNull = _bodyStyle;

    final blocks = _resolveBlocks(widget.text);
    if (blocks.isEmpty) {
      _blockCache.clear();
      return const SizedBox.shrink();
    }

    if (blocks.length == 1) {
      _blockCache.clear();
      final rendered = _prepareBlockText(
        blocks.single,
        isLiveTail: widget.streaming,
      );
      return _wrapMediaScope(
        context,
        GptMarkdownTheme(
          gptThemeData: _markdownTheme,
          child: _buildSingleGptMarkdown(rendered),
        ),
      );
    }

    final settledLimit = widget.streaming ? blocks.length - 1 : blocks.length;
    if (_blockCache.length > settledLimit) {
      _blockCache.removeRange(settledLimit, _blockCache.length);
    }

    final children = <Widget>[];
    for (var i = 0; i < blocks.length; i++) {
      if (i > 0) {
        children.add(const SizedBox(height: ChatMarkdown.blockGap));
      }
      final rawBlock = blocks[i];
      final isLiveTail = widget.streaming && i == blocks.length - 1;
      if (!isLiveTail &&
          i < _blockCache.length &&
          _blockCache[i].rawText == rawBlock) {
        children.add(_blockCache[i].widget);
        continue;
      }

      final prepared = _prepareBlockText(rawBlock, isLiveTail: isLiveTail);
      final blockWidget = RepaintBoundary(
        key: ValueKey('md-block-$i'),
        child: _MarkdownBlockNode(text: prepared, config: _blockConfig),
      );
      if (!isLiveTail) {
        final entry = (rawText: rawBlock, widget: blockWidget);
        if (i < _blockCache.length) {
          _blockCache[i] = entry;
        } else {
          _blockCache.add(entry);
        }
      }
      children.add(blockWidget);
    }

    return _wrapMediaScope(
      context,
      GptMarkdownTheme(
        gptThemeData: _markdownTheme,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  static Widget _buildMarkdownImage(
    BuildContext context,
    String url,
    double? width,
    double? height,
  ) => ChatMarkdownImage(url: url, width: width, height: height);
}

class _MarkdownBlockNode extends StatelessWidget {
  const _MarkdownBlockNode({required this.text, required this.config});

  final String text;
  final GptMarkdownConfig config;

  @override
  Widget build(BuildContext context) =>
      MdWidget(context, text, true, isRoot: true, config: config);
}

class _ParagraphBreak extends NewLines {
  @override
  InlineSpan span(
    BuildContext context,
    String text,
    GptMarkdownConfig config,
  ) => const TextSpan(
    children: [
      TextSpan(text: '\n'),
      TextSpan(
        text: '\n',
        style: TextStyle(fontSize: AppSpacing.s, height: 1),
      ),
    ],
  );
}

class _ChatBlockQuote extends BlockQuote {
  static final _quotePrefix = RegExp(r'^ *>');
  static final _alertRegex = RegExp(
    r'^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION|INFO|DANGER|ERROR)\](?:[ \t]*([^\n]*))?(?:\n([\s\S]*))?$',
    caseSensitive: false,
  );
  late final RegExp _cachedExp = super.exp;

  @override
  RegExp get exp => _cachedExp;

  @override
  InlineSpan span(BuildContext context, String text, GptMarkdownConfig config) {
    final match = _cachedExp.firstMatch(text);
    final dataBuilder = StringBuffer();
    final m = match?[0] ?? '';
    for (final each in m.split('\n')) {
      if (_quotePrefix.hasMatch(each)) {
        var subString = each.trimLeft().substring(1);
        if (subString.startsWith(' ')) {
          subString = subString.substring(1);
        }
        dataBuilder.writeln(subString);
      } else {
        dataBuilder.writeln(each);
      }
    }
    final data = dataBuilder.toString().trim();
    final alertMatch = _alertRegex.firstMatch(data);

    if (alertMatch != null) {
      final typeStr = alertMatch.group(1)!;
      final customTitle = alertMatch.group(2)?.trim();
      final bodyText = alertMatch.group(3)?.trim() ?? '';
      final alertType = ChatAlertType.fromString(typeStr);

      final theme = Theme.of(context);
      final bodyStyle = theme.textTheme.bodyMedium?.copyWith(
        fontSize: 14,
        height: 1.55,
        color: theme.colorScheme.onSurface,
      );
      final bodyConfig = config.copyWith(style: bodyStyle);
      final bodyWidget = bodyText.isNotEmpty
          ? MdWidget(context, bodyText, false, config: bodyConfig)
          : null;

      final titleStyle = theme.textTheme.labelLarge?.copyWith(
        color: alertType.resolveColor(context),
        fontWeight: FontWeight.w700,
        letterSpacing: 0.1,
      );
      final titleWidget = (customTitle != null && customTitle.isNotEmpty)
          ? MdWidget(
              context,
              customTitle,
              false,
              config: config.copyWith(style: titleStyle),
            )
          : null;

      return TextSpan(
        children: [
          scaledWidgetSpan(
            config: config,
            alignment: PlaceholderAlignment.bottom,
            child: ChatMarkdownAlert(
              type: alertType,
              title: customTitle,
              titleWidget: titleWidget,
              body: bodyWidget,
            ),
          ),
        ],
      );
    }

    // 标准引用
    final theme = Theme.of(context);
    final quoteStyle = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 14,
      height: 1.55,
      color: theme.colorScheme.onSurfaceVariant,
      fontStyle: FontStyle.italic,
    );
    final quoteConfig = config.copyWith(style: quoteStyle);
    final quoteWidget = MdWidget(context, data, false, config: quoteConfig);

    return TextSpan(
      children: [
        scaledWidgetSpan(
          config: config,
          alignment: PlaceholderAlignment.bottom,
          child: ChatMarkdownQuote(child: quoteWidget),
        ),
      ],
    );
  }
}

class _ChatUnorderedList extends UnOrderedList {
  static final _taskRegex = RegExp(r'^\[([ xX])\]\s+(.*)$');
  late final RegExp _cachedExp = super.exp;

  @override
  RegExp get exp => _cachedExp;

  @override
  Widget build(BuildContext context, String text, GptMarkdownConfig config) {
    final match = _cachedExp.firstMatch(text);
    final rawItem = match?[1]?.trim() ?? '';
    final taskMatch = _taskRegex.firstMatch(rawItem);
    if (taskMatch != null) {
      final checked = taskMatch.group(1)!.toLowerCase() == 'x';
      final itemText = taskMatch.group(2)!.trim();
      return _TaskListItem(
        checked: checked,
        itemText: itemText,
        config: config,
      );
    }
    final qy = context.qy;
    final itemStyle = config.style ?? Theme.of(context).textTheme.bodyLarge!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 9, right: 10),
            child: ExcludeSemantics(
              child: Transform.rotate(
                angle: math.pi / 4,
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: qy.ink2,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: markdownTextHasInlineSyntax(rawItem)
                ? MdWidget(context, rawItem, true, config: config)
                : Text(rawItem, style: itemStyle),
          ),
        ],
      ),
    );
  }
}

class _TaskListItem extends StatelessWidget {
  const _TaskListItem({
    required this.checked,
    required this.itemText,
    required this.config,
  });

  final bool checked;
  final String itemText;
  final GptMarkdownConfig config;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final itemStyle = (config.style ?? theme.textTheme.bodyLarge)!.copyWith(
      fontSize: 15,
      height: 1.5,
      color: checked ? colors.onSurfaceVariant : colors.onSurface,
      decoration: checked ? TextDecoration.lineThrough : null,
      decorationColor: colors.onSurfaceVariant,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3.5, right: AppSpacing.m),
            child: Container(
              width: 17,
              height: 17,
              decoration: BoxDecoration(
                color: checked ? colors.primary : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: checked ? colors.primary : colors.outlineVariant,
                  width: 1.5,
                ),
              ),
              alignment: Alignment.center,
              child: checked
                  ? Icon(LucideIcons.check, size: 12, color: colors.onPrimary)
                  : null,
            ),
          ),
          Expanded(
            child: markdownTextHasInlineSyntax(itemText)
                ? MdWidget(
                    context,
                    itemText,
                    true,
                    config: config.copyWith(style: itemStyle),
                  )
                : Text(itemText, style: itemStyle),
          ),
        ],
      ),
    );
  }
}

class _SpacedOrderedList extends OrderedList {
  @override
  Widget build(BuildContext context, String text, GptMarkdownConfig config) =>
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.xs),
        child: super.build(context, text, config),
      );
}

class _ScrollableBlockMath extends LatexMathMultiLine {
  @override
  Widget build(BuildContext context, String text, GptMarkdownConfig config) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final sheet = resolvedStyleSheet(context, config);
    final latex = sheet.latex ?? const LatexStyle();

    final content = super.build(
      context,
      text,
      config.copyWith(
        styleSheet: sheet.copyWith(
          latex: latex.copyWith(
            padding: EdgeInsets.zero,
            scrollBlockHorizontally: false,
          ),
        ),
      ),
    );

    return MediaQuery.withNoTextScaling(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Material(
          color: colors.surfaceContainerLowest,
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.controlAll,
            side: BorderSide(
              color: colors.outlineVariant.withValues(alpha: 0.4),
              width: 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: ChatMarkdownScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.l,
              vertical: AppSpacing.m,
            ),
            child: Center(child: content),
          ),
        ),
      ),
    );
  }
}
