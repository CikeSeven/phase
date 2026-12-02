import 'package:flutter/material.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/less.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/pgsql.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/scss.dart';
import 'package:re_highlight/languages/shell.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';

import '../../../core/utils/logger.dart';

class _HighlightCacheKey {
  _HighlightCacheKey(this.language, this.code)
    : hashCode = Object.hash(language, code.length, code.hashCode);

  final String language;
  final String code;

  @override
  final int hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _HighlightCacheKey &&
          other.hashCode == hashCode &&
          other.language == language &&
          other.code == code;
}

class _HighlightCacheEntry {
  const _HighlightCacheEntry(this.result, this.charCount);

  final HighlightResult? result;
  final int charCount;
}

class _RenderCacheKey {
  _RenderCacheKey({
    required this.result,
    required this.dark,
    required this.baseColor,
    required this.onSurfaceVariant,
    required this.error,
    required this.fontSize,
    required this.fontWeightIndex,
    required this.height,
  }) : hashCode = Object.hash(
         identityHashCode(result),
         dark,
         baseColor,
         onSurfaceVariant,
         error,
         fontSize,
         fontWeightIndex,
         height,
       );

  final HighlightResult result;
  final bool dark;
  final int baseColor;
  final int onSurfaceVariant;
  final int error;
  final double? fontSize;
  final int? fontWeightIndex;
  final double? height;

  @override
  final int hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _RenderCacheKey &&
          other.hashCode == hashCode &&
          identical(other.result, result) &&
          other.dark == dark &&
          other.baseColor == baseColor &&
          other.onSurfaceVariant == onSurfaceVariant &&
          other.error == error &&
          other.fontSize == fontSize &&
          other.fontWeightIndex == fontWeightIndex &&
          other.height == height;
}

abstract final class ChatCodeHighlighter {
  /// 单块超过此长度跳过全量词法高亮，保证超长日志/转储不阻塞 UI 线程。
  static const int _maxHighlightChars = 24000;

  /// 解析结果 LRU 上限（条目数与总字符数双重约束）。
  static const int _maxCacheEntries = 160;
  static const int _maxCacheChars = 600000;

  static final _whitespaceSplit = RegExp(r'\s+');
  static final _parseCache = <_HighlightCacheKey, _HighlightCacheEntry>{};
  static int _cachedChars = 0;

  static final _renderCache = <_RenderCacheKey, TextSpan>{};
  static const int _maxRenderCacheEntries = 160;

  static final _themeCache = <(bool, int, int), Map<String, TextStyle>>{};

  static final _highlight = Highlight()
    ..registerLanguages({
      'bash': langBash,
      'c': langC,
      'cpp': langCpp,
      'csharp': langCsharp,
      'css': langCss,
      'dart': langDart,
      'diff': langDiff,
      'dockerfile': langDockerfile,
      'go': langGo,
      'ini': langIni,
      'java': langJava,
      'javascript': langJavascript,
      'json': langJson,
      'kotlin': langKotlin,
      'less': langLess,
      'lua': langLua,
      'makefile': langMakefile,
      'markdown': langMarkdown,
      'pgsql': langPgsql,
      'php': langPhp,
      'powershell': langPowershell,
      'python': langPython,
      'ruby': langRuby,
      'rust': langRust,
      'scss': langScss,
      'shell': langShell,
      'sql': langSql,
      'swift': langSwift,
      'typescript': langTypescript,
      'xml': langXml,
      'yaml': langYaml,
    });

  /// 明确的纯文本/日志标识直接跳过词法扫描，避免误触多语言猜测。
  static const _plainLanguages = <String>{
    'text',
    'txt',
    'plaintext',
    'plain',
    'log',
    'logs',
    'output',
    'stdout',
    'stderr',
    'csv',
    'tsv',
    'raw',
    'none',
    'ascii',
  };

  static const _aliases = <String, String>{
    'js': 'javascript',
    'jsx': 'javascript',
    'mjs': 'javascript',
    'cjs': 'javascript',
    'ts': 'typescript',
    'tsx': 'typescript',
    'mts': 'typescript',
    'cts': 'typescript',
    'py': 'python',
    'py3': 'python',
    'python3': 'python',
    'sh': 'bash',
    'shell': 'bash',
    'zsh': 'bash',
    'bash': 'bash',
    'env': 'bash',
    'html': 'xml',
    'htm': 'xml',
    'xhtml': 'xml',
    'svg': 'xml',
    'xml': 'xml',
    'yml': 'yaml',
    'yaml': 'yaml',
    'md': 'markdown',
    'markdown': 'markdown',
    'c++': 'cpp',
    'cpp': 'cpp',
    'cc': 'cpp',
    'cxx': 'cpp',
    'hpp': 'cpp',
    'h': 'c',
    'c': 'c',
    'c#': 'csharp',
    'cs': 'csharp',
    'csharp': 'csharp',
    'golang': 'go',
    'go': 'go',
    'rs': 'rust',
    'rust': 'rust',
    'rb': 'ruby',
    'ruby': 'ruby',
    'kt': 'kotlin',
    'kts': 'kotlin',
    'kotlin': 'kotlin',
    'json5': 'json',
    'jsonc': 'json',
    'json': 'json',
    'docker': 'dockerfile',
    'dockerfile': 'dockerfile',
    'ps1': 'powershell',
    'pwsh': 'powershell',
    'powershell': 'powershell',
    'make': 'makefile',
    'makefile': 'makefile',
    'patch': 'diff',
    'diff': 'diff',
    'postgres': 'pgsql',
    'postgresql': 'pgsql',
    'pgsql': 'pgsql',
    'mysql': 'sql',
    'sql': 'sql',
    'sass': 'scss',
    'scss': 'scss',
    'less': 'less',
    'ini': 'ini',
    'toml': 'ini',
    'properties': 'ini',
    'conf': 'ini',
    'gradle': 'java',
    'groovy': 'java',
    'lock': 'yaml',
    'mod': 'go',
    'lua': 'lua',
    'php': 'php',
    'dart': 'dart',
    'java': 'java',
    'swift': 'swift',
  };

  static String formatLanguageName(String language) {
    final trimmed = language.trim();
    if (trimmed.isEmpty) return '代码';
    final clean = trimmed.toLowerCase().split(_whitespaceSplit).first;
    switch (clean) {
      case 'js' || 'javascript':
        return 'JavaScript';
      case 'ts' || 'typescript':
        return 'TypeScript';
      case 'jsx':
        return 'JSX';
      case 'tsx':
        return 'TSX';
      case 'py' || 'python' || 'py3' || 'python3':
        return 'Python';
      case 'dart':
        return 'Dart';
      case 'rs' || 'rust':
        return 'Rust';
      case 'go' || 'golang':
        return 'Go';
      case 'c':
        return 'C';
      case 'cpp' || 'c++' || 'cc' || 'cxx':
        return 'C++';
      case 'cs' || 'c#' || 'csharp':
        return 'C#';
      case 'java':
        return 'Java';
      case 'kt' || 'kotlin' || 'kts':
        return 'Kotlin';
      case 'swift':
        return 'Swift';
      case 'html' || 'htm':
        return 'HTML';
      case 'css':
        return 'CSS';
      case 'scss' || 'sass':
        return 'SCSS';
      case 'less':
        return 'Less';
      case 'json' || 'jsonc' || 'json5':
        return 'JSON';
      case 'yaml' || 'yml':
        return 'YAML';
      case 'md' || 'markdown':
        return 'Markdown';
      case 'sql' || 'mysql':
        return 'SQL';
      case 'pgsql' || 'postgres' || 'postgresql':
        return 'PostgreSQL';
      case 'sh' || 'bash' || 'shell' || 'zsh':
        return 'Shell';
      case 'dockerfile' || 'docker':
        return 'Dockerfile';
      case 'xml' || 'svg':
        return 'XML';
      case 'php':
        return 'PHP';
      case 'rb' || 'ruby':
        return 'Ruby';
      case 'lua':
        return 'Lua';
      case 'powershell' || 'ps1' || 'pwsh':
        return 'PowerShell';
      case 'diff' || 'patch':
        return 'Diff';
      case 'makefile' || 'make':
        return 'Makefile';
      case 'ini' || 'toml':
        return 'INI';
      default:
        if (clean.isEmpty) return '代码';
        return clean[0].toUpperCase() + clean.substring(1);
    }
  }

  /// O(1) 头部启发式语言识别，替代对全部 31 套词法规则做同步 `highlightAuto`。
  static String? _guessLanguage(String code) {
    final trimmed = code.trimLeft();
    if (trimmed.isEmpty) return null;
    final sample = trimmed.length > 256 ? trimmed.substring(0, 256) : trimmed;

    final first = sample.codeUnitAt(0);
    if (first == 0x7B || first == 0x5B) {
      // '{' 或 '['
      final endTrimmed = code.trimRight();
      if ((first == 0x7B && endTrimmed.endsWith('}')) ||
          (first == 0x5B && endTrimmed.endsWith(']'))) {
        if (sample.contains('"')) return 'json';
      }
    }
    if (sample.startsWith('diff --git ') ||
        (sample.startsWith('--- ') && sample.contains('\n+++ '))) {
      return 'diff';
    }
    if (sample.startsWith('#!/') || sample.startsWith(r'$ ')) {
      return 'bash';
    }
    if (first == 0x3C &&
        (sample.contains('</') ||
            sample.contains('/>') ||
            sample.startsWith('<!DOCTYPE') ||
            sample.startsWith('<?xml'))) {
      return 'xml';
    }
    final upper = sample.length > 32
        ? sample.substring(0, 32).toUpperCase()
        : sample.toUpperCase();
    if (upper.startsWith('SELECT ') ||
        upper.startsWith('INSERT ') ||
        upper.startsWith('UPDATE ') ||
        upper.startsWith('DELETE ') ||
        upper.startsWith('CREATE TABLE ') ||
        upper.startsWith('WITH ')) {
      return 'sql';
    }
    if (sample.startsWith('FROM ') && sample.contains('\nRUN ')) {
      return 'dockerfile';
    }
    if (sample.startsWith("import 'package:") ||
        sample.startsWith("import 'dart:")) {
      return 'dart';
    }
    if (sample.startsWith('def ') && sample.contains(':')) {
      return 'python';
    }
    if (sample.startsWith('package ') && sample.contains('\nfunc ')) {
      return 'go';
    }
    if (sample.startsWith('fn ') && sample.contains('{')) {
      return 'rust';
    }
    return null;
  }

  static HighlightResult? parse(String? language, String code) {
    if (code.isEmpty || code.length > _maxHighlightChars) return null;

    String? resolved;
    if (language != null && language.isNotEmpty) {
      final raw = language.trim().toLowerCase().split(_whitespaceSplit).first;
      if (_plainLanguages.contains(raw)) return null;
      final candidate = _aliases[raw] ?? raw;
      if (_highlight.getLanguage(candidate) != null) {
        resolved = candidate;
      }
    }
    resolved ??= _guessLanguage(code);
    if (resolved == null) return null;

    final key = _HighlightCacheKey(resolved, code);
    final cached = _parseCache.remove(key);
    if (cached != null) {
      _parseCache[key] = cached;
      return cached.result;
    }

    HighlightResult? result;
    try {
      result = _highlight.highlight(code: code, language: resolved);
    } catch (_) {
      // 语法着色失败不能阻止阅读；不记录可能包含用户数据的异常和代码。
      AppLogger.warning('Markdown code highlighting failed.');
      return null;
    }

    _putCache(key, result, code.length);
    return result;
  }

  static void _putCache(
    _HighlightCacheKey key,
    HighlightResult? result,
    int charCount,
  ) {
    _parseCache[key] = _HighlightCacheEntry(result, charCount);
    _cachedChars += charCount;
    while (_parseCache.length > _maxCacheEntries ||
        _cachedChars > _maxCacheChars) {
      final oldestKey = _parseCache.keys.first;
      final removed = _parseCache.remove(oldestKey);
      if (removed != null) _cachedChars -= removed.charCount;
    }
  }

  static Map<String, TextStyle> _syntaxTheme(
    bool dark,
    Color onSurfaceVariant,
    Color error,
  ) {
    final cacheKey = (dark, onSurfaceVariant.toARGB32(), error.toARGB32());
    final existing = _themeCache[cacheKey];
    if (existing != null) return existing;
    if (_themeCache.length >= 8) _themeCache.clear();

    // 语法色独立于柔和的品牌色面，在代码卡片底色上保持对比与色相区分。
    final keyword = TextStyle(
      color: dark ? const Color(0xFFC792EA) : const Color(0xFF8A269D),
      fontWeight: FontWeight.w600,
    );
    final string = TextStyle(
      color: dark ? const Color(0xFF8FDBA2) : const Color(0xFF19713B),
    );
    final number = TextStyle(
      color: dark ? const Color(0xFFFFB86B) : const Color(0xFFAC4B16),
    );
    final type = TextStyle(
      color: dark ? const Color(0xFFF4D17C) : const Color(0xFF875600),
    );
    final title = TextStyle(
      color: dark ? const Color(0xFF82AAFF) : const Color(0xFF145BBD),
      fontWeight: FontWeight.w600,
    );
    final property = TextStyle(
      color: dark ? const Color(0xFF79DCE8) : const Color(0xFF086D83),
    );
    final comment = TextStyle(
      color: dark ? const Color(0xFF91A4BE) : const Color(0xFF586B84),
      fontStyle: FontStyle.italic,
    );
    return _themeCache[cacheKey] = {
      'keyword': keyword,
      'selector-tag': keyword,
      'selector-id': title,
      'selector-class': title,
      'selector-attr': property,
      'selector-pseudo': keyword,
      'tag': keyword,
      'name': keyword,
      'meta': keyword,
      'doctag': keyword,
      'string': string,
      'regexp': string,
      'addition': string,
      'number': number,
      'literal': number,
      'symbol': number,
      'type': type,
      'built_in': type,
      'title': title,
      'title.class': type,
      'title.class.inherited': type,
      'title.function': title,
      'title.function.invoke': title,
      'attr': property,
      'attribute': property,
      'property': property,
      'variable': property,
      'variable.language': keyword,
      'variable.constant': number,
      'operator': keyword,
      'punctuation': TextStyle(color: onSurfaceVariant),
      'comment': comment,
      'quote': comment,
      'deletion': TextStyle(color: error),
      'strong': const TextStyle(fontWeight: FontWeight.w700),
      'emphasis': const TextStyle(fontStyle: FontStyle.italic),
    };
  }

  static TextSpan render(
    BuildContext context,
    HighlightResult? result,
    String code,
    TextStyle style,
  ) {
    if (result == null) return TextSpan(text: code, style: style);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final renderKey = _RenderCacheKey(
      result: result,
      dark: dark,
      baseColor: style.color?.toARGB32() ?? 0,
      onSurfaceVariant: colors.onSurfaceVariant.toARGB32(),
      error: colors.error.toARGB32(),
      fontSize: style.fontSize,
      fontWeightIndex: style.fontWeight?.value,
      height: style.height,
    );
    final cached = _renderCache.remove(renderKey);
    if (cached != null) {
      _renderCache[renderKey] = cached;
      return cached;
    }

    final syntaxTheme = _syntaxTheme(
      dark,
      colors.onSurfaceVariant,
      colors.error,
    );
    try {
      final renderer = TextSpanRenderer(style, syntaxTheme);
      result.render(renderer);
      final span = renderer.span ?? TextSpan(text: code, style: style);
      _renderCache[renderKey] = span;
      if (_renderCache.length > _maxRenderCacheEntries) {
        _renderCache.remove(_renderCache.keys.first);
      }
      return span;
    } catch (_) {
      AppLogger.warning('Markdown code coloring failed.');
      return TextSpan(text: code, style: style);
    }
  }
}
