import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/native/phase_core.dart';
import '../../core/theme/qiaoyue_syntax.dart';

/// Parsed syntax highlight output backed by Rust `tree-sitter` UTF-16 flat triples:
/// `[u16Start, u16End, slotId, ...]`.
@immutable
final class CodeHighlightData {
  const CodeHighlightData({required this.runs});

  /// Flat `[start, end, slot, ...]` UTF-16 triples.
  final Uint32List runs;

  bool get isEmpty => runs.isEmpty;
}

/// Syntax highlighting facade backed by Rust `phase-doc` (`tree-sitter` 20 languages +
/// fast generic lexer fallback), mapping 1-byte Qiaoyue slots directly to
/// [QiaoyueSyntaxPalette] with zero FFI cost on theme changes.
abstract final class ChatCodeHighlighter {
  static const int _maxHighlightChars = 256 * 1024;
  static const int _maxRenderCacheEntries = 192;
  static const int _maxParseCacheEntries = 256;
  static const int _maxParseCacheChars = 32 * 1024;

  static final LinkedHashMap<Object, TextSpan> _renderCache =
      LinkedHashMap<Object, TextSpan>();
  static final LinkedHashMap<(String, String), CodeHighlightData> _parseCache =
      LinkedHashMap<(String, String), CodeHighlightData>();

  static const Set<String> _plainLanguages = {
    'plain',
    'plaintext',
    'text',
    'txt',
    'log',
    'logs',
    'csv',
    'tsv',
    'output',
    'stdout',
    'stderr',
    'none',
    'raw',
  };

  static const Map<String, String> _displayNames = {
    'js': 'JavaScript',
    'javascript': 'JavaScript',
    'jsx': 'JSX',
    'ts': 'TypeScript',
    'typescript': 'TypeScript',
    'tsx': 'TSX',
    'py': 'Python',
    'python': 'Python',
    'dart': 'Dart',
    'rs': 'Rust',
    'rust': 'Rust',
    'go': 'Go',
    'java': 'Java',
    'kt': 'Kotlin',
    'kotlin': 'Kotlin',
    'swift': 'Swift',
    'c': 'C',
    'cpp': 'C++',
    'c++': 'C++',
    'cs': 'C#',
    'csharp': 'C#',
    'sh': 'Shell',
    'bash': 'Bash',
    'zsh': 'Zsh',
    'shell': 'Shell',
    'json': 'JSON',
    'yaml': 'YAML',
    'yml': 'YAML',
    'toml': 'TOML',
    'xml': 'XML',
    'html': 'HTML',
    'css': 'CSS',
    'scss': 'SCSS',
    'sql': 'SQL',
    'md': 'Markdown',
    'markdown': 'Markdown',
    'diff': 'Diff',
    'dockerfile': 'Dockerfile',
  };

  static String formatLanguageName(String language) {
    final trimmed = language.trim();
    if (trimmed.isEmpty) return '代码';
    final head = trimmed.split(RegExp(r'\s+')).first;
    final lower = head.toLowerCase();
    return _displayNames[lower] ?? head;
  }

  static String? languageForPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return null;
    if (PhaseCore.isInitialized) {
      return PhaseCore.doc.languageForPath(trimmed);
    }
    return _fallbackLanguageForPath(trimmed);
  }

  static CodeHighlightData? parse(
    String? language,
    String code, {
    bool cache = true,
  }) {
    if (code.isEmpty || code.length > _maxHighlightChars) return null;
    final trimmedLang = language?.trim();
    if (trimmedLang != null &&
        trimmedLang.isNotEmpty &&
        _plainLanguages.contains(trimmedLang.toLowerCase())) {
      return null;
    }
    if (!PhaseCore.isInitialized) return null;
    final normalizedLang = (trimmedLang == null || trimmedLang.isEmpty)
        ? ''
        : trimmedLang.toLowerCase();
    final canCache = cache && code.length <= _maxParseCacheChars;
    final cacheKey = canCache ? (normalizedLang, code) : null;
    if (cacheKey != null) {
      final hit = _parseCache.remove(cacheKey);
      if (hit != null) {
        _parseCache[cacheKey] = hit;
        return hit.isEmpty ? null : hit;
      }
    }
    final runs = PhaseCore.doc.highlightCodeSync(
      normalizedLang.isEmpty ? null : trimmedLang,
      code,
    );
    final data = CodeHighlightData(runs: runs);
    if (cacheKey != null) {
      _parseCache[cacheKey] = data;
      if (_parseCache.length > _maxParseCacheEntries) {
        _parseCache.remove(_parseCache.keys.first);
      }
    }
    return data.isEmpty ? null : data;
  }

  /// Renders zero-copy Rust UTF-16 highlight triples `[start, end, slot, ...]` into a
  /// flat [TextSpan] styled with [QiaoyueSyntaxPalette].
  static TextSpan render(
    BuildContext context,
    CodeHighlightData? result,
    String code,
    TextStyle style, {
    QiaoyueSyntaxPalette? palette,
    bool cache = true,
  }) {
    if (code.isEmpty || result == null || result.runs.isEmpty) {
      return TextSpan(text: code, style: style);
    }
    final resolvedPalette = palette ?? QiaoyueSyntaxPalette.of(context);
    final cacheKey = cache
        ? (
            identityHashCode(result.runs),
            code.length,
            resolvedPalette.keyword.toARGB32(),
            style.fontSize,
            style.color?.toARGB32(),
          )
        : null;
    if (cacheKey != null) {
      final hit = _renderCache.remove(cacheKey);
      if (hit != null) {
        _renderCache[cacheKey] = hit;
        return hit;
      }
    }

    final span = renderFromRuns(
      runs: result.runs,
      code: code,
      style: style,
      palette: resolvedPalette,
    );

    if (cacheKey != null) {
      _renderCache[cacheKey] = span;
      if (_renderCache.length > _maxRenderCacheEntries) {
        _renderCache.remove(_renderCache.keys.first);
      }
    }
    return span;
  }

  /// Direct O(N) builder from flat UTF-16 triples — zero regex, zero recursion, zero FFI.
  static TextSpan renderFromRuns({
    required Uint32List runs,
    required String code,
    required TextStyle style,
    required QiaoyueSyntaxPalette palette,
  }) {
    if (code.isEmpty || runs.isEmpty) {
      return TextSpan(text: code, style: style);
    }
    final slotStyles = _buildSlotStyles(palette);
    final children = <InlineSpan>[];
    final codeLen = code.length;
    var cursor = 0;

    for (var i = 0; i + 2 < runs.length; i += 3) {
      final start = runs[i];
      final end = runs[i + 1];
      final slot = runs[i + 2];
      if (start < cursor || end <= start || end > codeLen) continue;
      if (start > cursor) {
        children.add(TextSpan(text: code.substring(cursor, start)));
      }
      final tokenStyle = slot < slotStyles.length ? slotStyles[slot] : null;
      children.add(
        TextSpan(text: code.substring(start, end), style: tokenStyle),
      );
      cursor = end;
    }

    if (cursor < codeLen) {
      children.add(TextSpan(text: code.substring(cursor)));
    }
    if (children.isEmpty) {
      return TextSpan(text: code, style: style);
    }
    return TextSpan(style: style, children: children);
  }

  static TextSpan highlight(
    BuildContext context, {
    required String? language,
    required String code,
    required TextStyle style,
    QiaoyueSyntaxPalette? palette,
    bool cache = true,
  }) {
    final parsed = parse(language, code, cache: cache);
    return render(context, parsed, code, style, palette: palette, cache: cache);
  }

  static List<TextStyle?> _buildSlotStyles(QiaoyueSyntaxPalette p) => [
    null, // 0 = plain
    TextStyle(color: p.keyword, fontWeight: FontWeight.w600), // 1
    TextStyle(color: p.function), // 2
    TextStyle(color: p.type), // 3
    TextStyle(color: p.string), // 4
    TextStyle(color: p.number), // 5
    TextStyle(color: p.command, fontWeight: FontWeight.w600), // 6
    TextStyle(color: p.meta), // 7
    TextStyle(color: p.comment, fontStyle: FontStyle.italic), // 8
    TextStyle(color: p.punctuation), // 9
    TextStyle(color: p.addition), // 10
    TextStyle(color: p.deletion), // 11
  ];

  static String? _fallbackLanguageForPath(String path) {
    final normalized = path.replaceAll('\\', '/');
    final base = normalized.split('/').last.toLowerCase();
    if (base == 'dockerfile' || base.startsWith('dockerfile.')) {
      return 'dockerfile';
    }
    if (base == 'makefile' || base == 'gnumakefile') return 'makefile';
    final dot = base.lastIndexOf('.');
    if (dot < 0 || dot == base.length - 1) return null;
    return switch (base.substring(dot + 1)) {
      'dart' => 'dart',
      'kt' || 'kts' => 'kotlin',
      'java' => 'java',
      'rs' => 'rust',
      'py' || 'pyi' => 'python',
      'js' || 'mjs' || 'cjs' || 'jsx' => 'javascript',
      'ts' => 'typescript',
      'tsx' => 'tsx',
      'json' || 'arb' || 'jsonc' => 'json',
      'yaml' || 'yml' => 'yaml',
      'toml' => 'toml',
      'md' || 'markdown' => 'markdown',
      'sh' || 'bash' || 'zsh' => 'bash',
      'c' || 'h' => 'c',
      'cc' || 'cpp' || 'cxx' || 'hpp' || 'hh' => 'cpp',
      'go' => 'go',
      'swift' => 'swift',
      'sql' => 'sql',
      'html' || 'htm' || 'xml' || 'svg' => 'html',
      'css' || 'scss' || 'less' => 'css',
      'diff' || 'patch' => 'diff',
      _ => null,
    };
  }
}
