import '../chat/chat_code_highlighter.dart';

/// Shell 命令词元类别；颜色映射见 `shell_command_highlighter.dart`。
enum ShellTokenKind {
  plain,
  command,
  keyword,
  operator,
  option,
  string,
  variable,
  number,
  comment,
  punctuation,
  function,

  /// Here 文档起止定界符。
  heredocMarker,

  /// Here 文档正文；[ShellToken.language] 非空时按目标文件语言二次着色。
  heredocBody,
}

class ShellToken {
  const ShellToken(this.kind, this.start, this.end, {this.language});

  final ShellTokenKind kind;
  final int start;
  final int end;
  final String? language;

  @override
  String toString() => 'ShellToken($kind, $start, $end)';
}

/// 面向终端卡片的轻量 Shell 词法扫描器（单遍、O(n)、不构建语法树）。
///
/// 输入：任意命令文本（可多行，可含管道、命令替换与 Here 文档）。
/// 输出：首尾相接、覆盖全文的 [ShellToken] 列表，相邻同类词元已合并。
/// 规则要点：
/// - 「命令位」：行首、控制运算符（`|`、`&&`、`;` 等）、`$(`、反引号与 `then`/`do`
///   等关键字之后的首词为命令名；`sudo`/`env`/`timeout` 等包装命令之后仍处于命令位；
/// - 重定向（`>`、`2>&1` 等）后的首词视为目标文件而非命令；
/// - `<<EOF` Here 文档正文作为整体字符串，若重定向目标带扩展名
///   （`cat > app.py <<'EOF'`）则记录语言供渲染层按代码着色；
/// - 未闭合的引号 / 替换容错到文本末尾，绝不抛出异常。
class ShellCommandLexer {
  ShellCommandLexer._(this._src);

  static List<ShellToken> tokenize(String source) {
    if (source.isEmpty) return const [];
    final lexer = ShellCommandLexer._(source).._run();
    return lexer._tokens;
  }

  static const _keywords = <String>{
    'if',
    'then',
    'else',
    'elif',
    'fi',
    'case',
    'esac',
    'for',
    'select',
    'while',
    'until',
    'do',
    'done',
    'in',
    'function',
    'time',
    'coproc',
    '[[',
    ']]',
  };

  /// 之后仍处于命令位的关键字。
  static const _commandLeadingKeywords = <String>{
    'if',
    'then',
    'else',
    'elif',
    'while',
    'until',
    'do',
    'time',
    'coproc',
  };

  /// 包装命令：其后的首个非选项词仍是被执行的命令。
  static const _wrappers = <String>{
    'sudo',
    'doas',
    'env',
    'nohup',
    'exec',
    'command',
    'builtin',
    'nice',
    'xargs',
    'timeout',
    'watch',
    'stdbuf',
    'setsid',
    'strace',
  };

  /// 参数中的 `NAME=value` 按变量赋值着色的声明类命令。
  static const _declarators = <String>{
    'export',
    'local',
    'declare',
    'readonly',
    'typeset',
  };

  /// 从标准输入读取脚本的解释器：`python3 - <<'PY'` 的正文按对应语言着色。
  static const _interpreterLanguages = <String, String>{
    'python': 'python',
    'python3': 'python',
    'node': 'javascript',
    'bash': 'bash',
    'sh': 'bash',
    'zsh': 'bash',
    'ruby': 'ruby',
    'php': 'php',
    'lua': 'lua',
    'psql': 'pgsql',
    'sqlite3': 'sql',
    'mysql': 'sql',
  };

  static final _assignment = RegExp(r'[A-Za-z_][A-Za-z0-9_]*(\[[^\]]*\])?\+?=');
  static final _number = RegExp(r'^\d+(\.\d+)?$');
  static final _identifier = RegExp(r'[A-Za-z_][A-Za-z0-9_]*');

  final String _src;
  final _tokens = <ShellToken>[];
  var _i = 0;
  var _commandPosition = true;
  var _afterWrapper = false;
  var _redirectTarget = false;
  var _functionNameNext = false;
  var _heredocDelimiterNext = false;
  var _heredocStripTabs = false;
  var _substDepth = 0;
  var _inBacktick = false;
  String? _lastCommand;
  String? _lastRedirectPath;
  final _pendingHeredocs =
      <({String delimiter, bool stripTabs, String? commandLanguage})>[];

  int get _n => _src.length;

  void _emit(ShellTokenKind kind, int start, int end, {String? language}) {
    if (end <= start) return;
    if (_tokens.isNotEmpty && language == null) {
      final last = _tokens.last;
      if (last.kind == kind && last.end == start && last.language == null) {
        _tokens[_tokens.length - 1] = ShellToken(kind, last.start, end);
        return;
      }
    }
    _tokens.add(ShellToken(kind, start, end, language: language));
  }

  static bool _isBlank(int c) => c == 0x20 || c == 0x09 || c == 0x0D;

  /// 未加引号时结束一个词的字符：空白、换行与控制 / 重定向符号。
  static bool _isWordBreak(int c) =>
      _isBlank(c) ||
      c == 0x0A ||
      c == 0x3B || // ;
      c == 0x26 || // &
      c == 0x7C || // |
      c == 0x3C || // <
      c == 0x3E || // >
      c == 0x28 || // (
      c == 0x29; // )

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  void _run() {
    while (_i < _n) {
      final c = _src.codeUnitAt(_i);
      if (_isBlank(c)) {
        _emit(ShellTokenKind.plain, _i, ++_i);
        continue;
      }
      if (c == 0x0A) {
        _emit(ShellTokenKind.plain, _i, ++_i);
        _newLine();
        continue;
      }
      if (c == 0x5C && _i + 1 < _n && _src.codeUnitAt(_i + 1) == 0x0A) {
        // 行尾续行符：逻辑上仍是同一条命令，不重置命令位。
        _emit(ShellTokenKind.punctuation, _i, _i + 1);
        _emit(ShellTokenKind.plain, _i + 1, _i + 2);
        _i += 2;
        continue;
      }
      if (c == 0x23) {
        // 循环顶部必然处于词首，`#` 起始即注释。
        final end = _lineEnd(_i);
        _emit(ShellTokenKind.comment, _i, end);
        _i = end;
        continue;
      }
      final opLength = _operatorLength(_i);
      if (opLength > 0) {
        _handleOperator(_i, _i + opLength);
        continue;
      }
      _readWord();
    }
  }

  int _lineEnd(int from) {
    final end = _src.indexOf('\n', from);
    return end < 0 ? _n : end;
  }

  void _newLine() {
    _commandPosition = true;
    _afterWrapper = false;
    _redirectTarget = false;
    _functionNameNext = false;
    _heredocDelimiterNext = false;
    _lastCommand = null;
    if (_pendingHeredocs.isNotEmpty) _readHeredocBodies();
    _lastRedirectPath = null;
  }

  /// 逐个消费排队中的 Here 文档正文，直到遇到与定界符相同的整行。
  ///
  /// 正文语言优先取同一行重定向目标的扩展名（`cat <<EOF > app.py` 与
  /// `cat > app.py <<EOF` 两种顺序都在换行时才能确定），其次取解释器命令名。
  void _readHeredocBodies() {
    final pending = List.of(_pendingHeredocs);
    _pendingHeredocs.clear();
    final redirectPath = _lastRedirectPath;
    final pathLanguage = redirectPath == null
        ? null
        : ChatCodeHighlighter.languageForPath(redirectPath);
    for (final doc in pending) {
      final language = pathLanguage ?? doc.commandLanguage;
      final bodyStart = _i;
      var bodyEnd = _n;
      var markerStart = -1;
      var markerEnd = -1;
      var lineStart = _i;
      while (lineStart < _n) {
        final lineEnd = _lineEnd(lineStart);
        var contentStart = lineStart;
        if (doc.stripTabs) {
          while (contentStart < lineEnd &&
              _src.codeUnitAt(contentStart) == 0x09) {
            contentStart++;
          }
        }
        var contentEnd = lineEnd;
        if (contentEnd > contentStart &&
            _src.codeUnitAt(contentEnd - 1) == 0x0D) {
          contentEnd--;
        }
        if (_src.substring(contentStart, contentEnd) == doc.delimiter) {
          bodyEnd = lineStart;
          markerStart = contentStart;
          markerEnd = contentEnd;
          break;
        }
        lineStart = lineEnd < _n ? lineEnd + 1 : _n;
      }
      if (bodyEnd > bodyStart) {
        _tokens.add(
          ShellToken(
            ShellTokenKind.heredocBody,
            bodyStart,
            bodyEnd,
            language: language,
          ),
        );
      }
      if (markerStart < 0) {
        _i = _n;
        return;
      }
      _emit(ShellTokenKind.plain, bodyEnd, markerStart);
      _emit(ShellTokenKind.heredocMarker, markerStart, markerEnd);
      final lineEnd = _lineEnd(markerEnd);
      _emit(ShellTokenKind.plain, markerEnd, lineEnd);
      if (lineEnd >= _n) {
        _i = _n;
        return;
      }
      _emit(ShellTokenKind.plain, lineEnd, lineEnd + 1);
      _i = lineEnd + 1;
    }
  }

  /// 在词首识别控制 / 重定向运算符，返回长度；含 `2>`、`2>&1` 等文件描述符前缀。
  int _operatorLength(int at) {
    var j = at;
    while (j < _n && _isDigit(_src.codeUnitAt(j))) {
      j++;
    }
    final hasFd = j > at;
    if (hasFd) {
      if (j >= _n) return 0;
      final next = _src.codeUnitAt(j);
      if (next != 0x3E && next != 0x3C) return 0;
    }
    const operators = [
      '&>>',
      '<<<',
      '<<-',
      '&&',
      '||',
      ';;',
      '|&',
      '&>',
      '>>',
      '>&',
      '>|',
      '<<',
      '<&',
      '<>',
      '|',
      ';',
      '&',
      '>',
      '<',
      '(',
      ')',
    ];
    for (final op in operators) {
      if (_src.startsWith(op, j)) {
        var end = j + op.length;
        if (op == '>&' || op == '<&') {
          // `2>&1`、`>&-` 中的目标描述符并入运算符。
          final targetStart = end;
          while (end < _n && _isDigit(_src.codeUnitAt(end))) {
            end++;
          }
          if (end == targetStart && end < _n && _src.codeUnitAt(end) == 0x2D) {
            end++;
          }
        }
        return end - at;
      }
    }
    return 0;
  }

  void _handleOperator(int start, int end) {
    _emit(ShellTokenKind.operator, start, end);
    _i = end;
    final op = _src.substring(start, end).replaceFirst(RegExp(r'^\d+'), '');
    switch (op) {
      case '&&' || '||' || ';;' || '|&' || '|' || ';' || '&' || '(':
        _commandPosition = true;
        _afterWrapper = false;
        _redirectTarget = false;
        _lastCommand = null;
      case ')':
        if (_substDepth > 0) _substDepth--;
        _commandPosition = false;
        _afterWrapper = false;
      case '<<' || '<<-':
        _heredocDelimiterNext = true;
        _heredocStripTabs = op == '<<-';
      default:
        // 已携带目标描述符的 `2>&1` / `>&-` 无需再读取目标词。
        final last = _src.codeUnitAt(end - 1);
        _redirectTarget = !(_isDigit(last) || last == 0x2D);
    }
  }

  /// 词首到第一个引号、`$`、反斜杠、反引号或分词符之前的裸文本。
  int _bareEnd(int from) {
    var j = from;
    while (j < _n) {
      final c = _src.codeUnitAt(j);
      if (_isWordBreak(c) ||
          c == 0x27 || // '
          c == 0x22 || // "
          c == 0x24 || // $
          c == 0x5C || // \
          c == 0x60) {
        break;
      }
      j++;
    }
    return j;
  }

  bool _wordEndsAt(int j) => j >= _n || _isWordBreak(_src.codeUnitAt(j));

  void _readWord() {
    final start = _i;
    final bareEnd = _bareEnd(start);
    final bare = _src.substring(start, bareEnd);
    final wholeBare = _wordEndsAt(bareEnd);

    if (_heredocDelimiterNext) {
      _heredocDelimiterNext = false;
      final end = _scanWordEnd(start);
      final raw = _src.substring(start, end);
      final delimiter = raw.replaceAll(RegExp('[\'"\\\\]'), '');
      _emit(ShellTokenKind.heredocMarker, start, end);
      _i = end;
      if (delimiter.isNotEmpty) {
        _pendingHeredocs.add((
          delimiter: delimiter,
          stripTabs: _heredocStripTabs,
          commandLanguage: _interpreterLanguages[_lastCommand],
        ));
      }
      return;
    }

    if (_redirectTarget) {
      _redirectTarget = false;
      final end = _scanWordEnd(start);
      _lastRedirectPath = _src
          .substring(start, end)
          .replaceAll(RegExp('[\'"]'), '');
      _readSegments(ShellTokenKind.plain);
      return;
    }

    if (_functionNameNext) {
      _functionNameNext = false;
      _readSegments(ShellTokenKind.function);
      return;
    }

    if (_commandPosition) {
      final assignment = _assignment.matchAsPrefix(_src, start);
      if (assignment != null) {
        _emitAssignment(start, assignment.end);
        _readSegments(ShellTokenKind.plain);
        return;
      }
      if (wholeBare && bare.isNotEmpty) {
        if (_keywords.contains(bare)) {
          _emit(ShellTokenKind.keyword, start, bareEnd);
          _i = bareEnd;
          _commandPosition = _commandLeadingKeywords.contains(bare);
          _afterWrapper = false;
          _functionNameNext = bare == 'function';
          return;
        }
        if (bare == '{' || bare == '!') {
          _emit(ShellTokenKind.operator, start, bareEnd);
          _i = bareEnd;
          return;
        }
        if (bare == '}') {
          _emit(ShellTokenKind.operator, start, bareEnd);
          _i = bareEnd;
          _commandPosition = false;
          return;
        }
      }
      if (_afterWrapper && bare.length > 1 && bare.startsWith('-')) {
        _readOption(start);
        return;
      }
      if (_afterWrapper && wholeBare && _number.hasMatch(bare)) {
        _emit(ShellTokenKind.number, start, bareEnd);
        _i = bareEnd;
        return;
      }
      if (bare.isEmpty) {
        // 以引号或变量开头的命令名（`"$EDITOR" file`）按片段自身着色。
        final c = _src.codeUnitAt(start);
        final opensSubstitution =
            c == 0x60 || (c == 0x24 && _src.startsWith(r'$(', start));
        if (!opensSubstitution) {
          _commandPosition = false;
          _afterWrapper = false;
        }
        _readSegments(ShellTokenKind.command);
        return;
      }
      _commandPosition = _wrappers.contains(bare);
      _afterWrapper = _commandPosition;
      _lastCommand = bare;
      _readSegments(ShellTokenKind.command);
      return;
    }

    if (bare.length > 1 && bare.startsWith('-')) {
      _readOption(start);
      return;
    }
    if (wholeBare && _number.hasMatch(bare)) {
      _emit(ShellTokenKind.number, start, bareEnd);
      _i = bareEnd;
      return;
    }
    if (_declarators.contains(_lastCommand)) {
      final assignment = _assignment.matchAsPrefix(_src, start);
      if (assignment != null) {
        _emitAssignment(start, assignment.end);
      }
    }
    _readSegments(ShellTokenKind.plain);
  }

  void _emitAssignment(int start, int end) {
    var nameEnd = end - 1;
    if (_src.codeUnitAt(nameEnd - 1) == 0x2B) nameEnd--; // +=
    _emit(ShellTokenKind.variable, start, nameEnd);
    _emit(ShellTokenKind.punctuation, nameEnd, end);
    _i = end;
  }

  /// `--name=value`：选项名着色，`=` 之后按普通参数处理。
  void _readOption(int start) {
    var j = start;
    while (j < _n) {
      final c = _src.codeUnitAt(j);
      if (c == 0x3D || // =
          _isWordBreak(c) ||
          c == 0x27 ||
          c == 0x22 ||
          c == 0x24 ||
          c == 0x5C ||
          c == 0x60) {
        break;
      }
      j++;
    }
    _emit(ShellTokenKind.option, start, j);
    _i = j;
    if (j < _n && _src.codeUnitAt(j) == 0x3D) {
      _emit(ShellTokenKind.punctuation, j, j + 1);
      _i = j + 1;
    }
    _readSegments(ShellTokenKind.plain);
  }

  /// 不着色地跳过一个完整词（含引号），用于提取定界符与重定向目标。
  int _scanWordEnd(int from) {
    var j = from;
    while (j < _n) {
      final c = _src.codeUnitAt(j);
      if (_isWordBreak(c)) break;
      if (c == 0x5C) {
        j = j + 2 > _n ? _n : j + 2;
      } else if (c == 0x27 || c == 0x22) {
        final close = _src.indexOf(String.fromCharCode(c), j + 1);
        j = close < 0 ? _n : close + 1;
      } else {
        j++;
      }
    }
    return j;
  }

  /// 读取词的剩余部分：裸文本按 [base] 着色，引号、变量与替换按各自类别。
  void _readSegments(ShellTokenKind base) {
    while (_i < _n) {
      final c = _src.codeUnitAt(_i);
      if (_isWordBreak(c)) return;
      switch (c) {
        case 0x5C: // 反斜杠转义：连同下一字符保持当前类别
          final end = _i + 2 > _n ? _n : _i + 2;
          _emit(base, _i, end);
          _i = end;
        case 0x27: // '
          final close = _src.indexOf("'", _i + 1);
          final end = close < 0 ? _n : close + 1;
          _emit(ShellTokenKind.string, _i, end);
          _i = end;
        case 0x22: // "
          _readDoubleQuoted();
        case 0x60: // `
          _emit(ShellTokenKind.operator, _i, ++_i);
          _inBacktick = !_inBacktick;
          _commandPosition = _inBacktick;
          _afterWrapper = false;
          return;
        case 0x24: // $
          if (_src.startsWith(r'$(', _i) && !_src.startsWith(r'$((', _i)) {
            _emit(ShellTokenKind.operator, _i, _i + 2);
            _i += 2;
            _substDepth++;
            _commandPosition = true;
            _afterWrapper = false;
            return;
          }
          _readDollar(inQuotes: false);
        default:
          final end = _bareEnd(_i);
          if (end == _i) {
            _emit(base, _i, ++_i);
          } else {
            _emit(base, _i, end);
            _i = end;
          }
      }
    }
  }

  void _readDoubleQuoted() {
    final start = _i;
    _i++;
    var segment = start;
    while (_i < _n) {
      final c = _src.codeUnitAt(_i);
      if (c == 0x22) {
        _i++;
        break;
      }
      if (c == 0x5C) {
        _i = _i + 2 > _n ? _n : _i + 2;
        continue;
      }
      if (c == 0x24 && _i + 1 < _n) {
        final next = _src.codeUnitAt(_i + 1);
        if (next == 0x7B || next == 0x28 || _isVariableStart(next)) {
          _emit(ShellTokenKind.string, segment, _i);
          _readDollar(inQuotes: true);
          segment = _i;
          continue;
        }
      }
      _i++;
    }
    _emit(ShellTokenKind.string, segment, _i);
  }

  static bool _isVariableStart(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      _isDigit(c) ||
      c == 0x40 || // @
      c == 0x2A || // *
      c == 0x23 || // #
      c == 0x3F || // ?
      c == 0x24 || // $
      c == 0x21 || // !
      c == 0x2D; // -

  /// `$name`、`${...}`、`$((...))`、`$'...'` 与引号内的 `$(...)`。
  void _readDollar({required bool inQuotes}) {
    final start = _i;
    if (_i + 1 >= _n) {
      _emit(ShellTokenKind.plain, _i, ++_i);
      return;
    }
    final next = _src.codeUnitAt(_i + 1);
    if (next == 0x27 && !inQuotes) {
      // $'...' ANSI-C 字符串，允许 \' 转义。
      var j = _i + 2;
      while (j < _n && _src.codeUnitAt(j) != 0x27) {
        j += _src.codeUnitAt(j) == 0x5C ? 2 : 1;
      }
      final end = j >= _n ? _n : j + 1;
      _emit(ShellTokenKind.string, start, end);
      _i = end;
      return;
    }
    if (next == 0x7B || next == 0x28) {
      final open = next;
      final close = open == 0x7B ? 0x7D : 0x29;
      var depth = 0;
      var j = _i + 1;
      while (j < _n) {
        final c = _src.codeUnitAt(j);
        if (c == open) depth++;
        if (c == close) {
          depth--;
          if (depth == 0) {
            j++;
            break;
          }
        }
        j++;
      }
      _emit(ShellTokenKind.variable, start, j);
      _i = j;
      return;
    }
    if (_isVariableStart(next)) {
      final match = _identifier.matchAsPrefix(_src, _i + 1);
      final end = match?.end ?? _i + 2;
      _emit(ShellTokenKind.variable, start, end);
      _i = end;
      return;
    }
    _emit(inQuotes ? ShellTokenKind.string : ShellTokenKind.plain, _i, ++_i);
  }
}
