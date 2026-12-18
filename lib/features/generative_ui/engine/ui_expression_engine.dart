import 'dart:math' as math;

import 'ui_limits.dart';

/// 受限表达式求值异常（供局部子树降级提示，不崩溃聊天）。
class UiExprException implements Exception {
  const UiExprException(this.message);
  final String message;

  @override
  String toString() => 'UiExprException: $message';
}

/// 生成式 UI 受限表达式解释器。
///
/// 仅支持纯表达式、白名单数学/金融/格式化/颜色/集合/路径函数，
/// 禁用任意代码执行、网络与文件系统访问；强制限制递归深度、步数与结果大小。
class UiExpressionEngine {
  UiExpressionEngine({
    this.maxDepth = UiResourceLimits.maxExprDepth,
    this.maxSteps = UiResourceLimits.maxExprSteps,
  });

  final int maxDepth;
  final int maxSteps;

  final Map<String, _ExprNode> _astCache = {};

  /// 解析并求值表达式，[scope] 仅作为只读数据作用域（绝不二次求值字符串）。
  Object? evaluate(String source, Map<String, Object?> scope) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length > UiResourceLimits.maxStringLength) {
      throw const UiExprException('表达式超出长度上限');
    }
    final ast = _parseCached(trimmed);
    final ctx = _EvalContext(scope, maxDepth: maxDepth, maxSteps: maxSteps);
    final result = ctx.eval(ast, 0);
    if (result is String && result.length > UiResourceLimits.maxStringLength) {
      throw const UiExprException('计算结果文本超出上限');
    }
    return result;
  }

  static const Set<String> allowedFunctions = {
    'map',
    'filter',
    'sortBy',
    'samplePath',
    'polyline',
    'abs',
    'min',
    'max',
    'clamp',
    'round',
    'floor',
    'ceil',
    'trunc',
    'sqrt',
    'pow',
    'exp',
    'log',
    'log10',
    'sin',
    'cos',
    'tan',
    'asin',
    'acos',
    'atan',
    'atan2',
    'hypot',
    'rad',
    'deg',
    'isFinite',
    'pmt',
    'fv',
    'fixed',
    'formatNumber',
    'fmt',
    'percent',
    'padStart',
    'rgb',
    'hex',
    'hsl',
    'arcPath',
    'str',
    'num',
    'len',
    'count',
    'trim',
    'lower',
    'upper',
    'includes',
    'contains',
    'join',
    'split',
    'replace',
    'range',
    'sum',
    'avg',
    'minOf',
    'maxOf',
    'pluck',
    'take',
    'slice',
    'at',
  };

  /// 校验语法与函数白名单是否合法，返回错误原因或 null。
  String? validateSyntax(String source) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) return '表达式为空';
    if (trimmed.length > UiResourceLimits.maxStringLength) {
      return '表达式超出长度上限';
    }
    try {
      final ast = _parseCached(trimmed);
      _validateAllowedCalls(ast);
      return null;
    } on UiExprException catch (e) {
      return e.message;
    }
  }

  static void _validateAllowedCalls(_ExprNode node) {
    switch (node) {
      case _CallExpr(:final name, :final args):
        if (!allowedFunctions.contains(name)) {
          throw UiExprException('未允许的函数：$name');
        }
        for (final arg in args) {
          _validateAllowedCalls(arg);
        }
      case _UnaryExpr(:final operand):
        _validateAllowedCalls(operand);
      case _BinaryExpr(:final left, :final right):
        _validateAllowedCalls(left);
        _validateAllowedCalls(right);
      case _TernaryExpr(:final cond, :final thenBranch, :final elseBranch):
        _validateAllowedCalls(cond);
        _validateAllowedCalls(thenBranch);
        _validateAllowedCalls(elseBranch);
      case _MemberExpr(:final target):
        _validateAllowedCalls(target);
      case _IndexExpr(:final target, :final index):
        _validateAllowedCalls(target);
        _validateAllowedCalls(index);
      case _ListExpr(:final items):
        for (final el in items) {
          _validateAllowedCalls(el);
        }
      case _MapExpr(:final entries):
        for (final (_, value) in entries) {
          _validateAllowedCalls(value);
        }
      case _LambdaExpr(:final body):
        _validateAllowedCalls(body);
      case _TemplateExpr(:final parts):
        for (final part in parts) {
          _validateAllowedCalls(part);
        }
      case _LitExpr() || _VarExpr():
        break;
    }
  }

  _ExprNode _parseCached(String src) {
    final existing = _astCache[src];
    if (existing != null) return existing;
    final tokens = _Lexer(src).tokenize();
    final parser = _Parser(tokens, maxDepth: maxDepth);
    final node = parser.parseExpression();
    if (!parser.isAtEnd) {
      throw UiExprException('表达式末尾存在多余符号：${parser.peek.lexeme}');
    }
    if (_astCache.length >= 512) _astCache.clear();
    _astCache[src] = node;
    return node;
  }
}

enum _TokType {
  number,
  string,
  template,
  ident,
  plus,
  minus,
  star,
  starStar,
  slash,
  percent,
  bang,
  eqEq,
  bangEq,
  lt,
  ltEq,
  gt,
  gtEq,
  andAnd,
  orOr,
  qQ,
  question,
  colon,
  comma,
  dot,
  arrow,
  lParen,
  rParen,
  lBracket,
  rBracket,
  lBrace,
  rBrace,
  eof,
}

class _Tok {
  const _Tok(this.type, this.lexeme, [this.literal]);
  final _TokType type;
  final String lexeme;
  final Object? literal;
}

class _Lexer {
  _Lexer(this.src);
  final String src;
  int _pos = 0;

  List<_Tok> tokenize() {
    final out = <_Tok>[];
    while (_pos < src.length) {
      final ch = src[_pos];
      if (_isSpace(ch)) {
        _pos++;
        continue;
      }
      if (_isDigit(ch) || (ch == '.' && _peekDigit(1))) {
        out.add(_readNumber());
        continue;
      }
      final closingQuote = _closingQuoteFor(ch);
      if (closingQuote != null) {
        out.add(_readString(closingQuote));
        continue;
      }
      if (ch == '`') {
        out.add(_readTemplate());
        continue;
      }
      if (_isIdentStart(ch)) {
        out.add(_readIdent());
        continue;
      }
      final two = _pos + 1 < src.length ? src.substring(_pos, _pos + 2) : '';
      switch (two) {
        case '**':
          out.add(const _Tok(_TokType.starStar, '**'));
          _pos += 2;
          continue;
        case '==':
          out.add(const _Tok(_TokType.eqEq, '=='));
          _pos += 2;
          continue;
        case '!=':
          out.add(const _Tok(_TokType.bangEq, '!='));
          _pos += 2;
          continue;
        case '<=':
          out.add(const _Tok(_TokType.ltEq, '<='));
          _pos += 2;
          continue;
        case '>=':
          out.add(const _Tok(_TokType.gtEq, '>='));
          _pos += 2;
          continue;
        case '&&':
          out.add(const _Tok(_TokType.andAnd, '&&'));
          _pos += 2;
          continue;
        case '||':
          out.add(const _Tok(_TokType.orOr, '||'));
          _pos += 2;
          continue;
        case '??':
          out.add(const _Tok(_TokType.qQ, '??'));
          _pos += 2;
          continue;
        case '=>':
          out.add(const _Tok(_TokType.arrow, '=>'));
          _pos += 2;
          continue;
      }
      _pos++;
      switch (ch) {
        case '+':
          out.add(const _Tok(_TokType.plus, '+'));
        case '-':
          out.add(const _Tok(_TokType.minus, '-'));
        case '*':
          out.add(const _Tok(_TokType.star, '*'));
        case '/':
          out.add(const _Tok(_TokType.slash, '/'));
        case '%':
          out.add(const _Tok(_TokType.percent, '%'));
        case '!':
          out.add(const _Tok(_TokType.bang, '!'));
        case '<':
          out.add(const _Tok(_TokType.lt, '<'));
        case '>':
          out.add(const _Tok(_TokType.gt, '>'));
        case '?':
          out.add(const _Tok(_TokType.question, '?'));
        case ':':
          out.add(const _Tok(_TokType.colon, ':'));
        case ',':
          out.add(const _Tok(_TokType.comma, ','));
        case '.':
          out.add(const _Tok(_TokType.dot, '.'));
        case '(':
          out.add(const _Tok(_TokType.lParen, '('));
        case ')':
          out.add(const _Tok(_TokType.rParen, ')'));
        case '[':
          out.add(const _Tok(_TokType.lBracket, '['));
        case ']':
          out.add(const _Tok(_TokType.rBracket, ']'));
        case '{':
          out.add(const _Tok(_TokType.lBrace, '{'));
        case '}':
          out.add(const _Tok(_TokType.rBrace, '}'));
        default:
          throw UiExprException('无法识别的字符：$ch');
      }
    }
    out.add(const _Tok(_TokType.eof, ''));
    return out;
  }

  bool _isSpace(String c) => c == ' ' || c == '\t' || c == '\n' || c == '\r';
  bool _isDigit(String c) => c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;
  bool _peekDigit(int offset) =>
      _pos + offset < src.length && _isDigit(src[_pos + offset]);

  static String? _closingQuoteFor(String c) => switch (c) {
    '"' => '"',
    "'" => "'",
    '“' => '”',
    '‘' => '’',
    _ => null,
  };

  bool _isIdentStart(String c) {
    final u = c.codeUnitAt(0);
    // 排除中英文弯引号，避免游离弯引号被误扫进标识符名
    if (u == 0x201C || u == 0x201D || u == 0x2018 || u == 0x2019) return false;
    return (u >= 65 && u <= 90) ||
        (u >= 97 && u <= 122) ||
        u == 95 ||
        u == 36 ||
        u >= 128;
  }

  bool _isIdentPart(String c) => _isIdentStart(c) || _isDigit(c);

  _Tok _readNumber() {
    final start = _pos;
    var hasDot = false;
    while (_pos < src.length) {
      final c = src[_pos];
      if (_isDigit(c)) {
        _pos++;
      } else if (c == '.' && !hasDot && _peekDigit(1)) {
        hasDot = true;
        _pos++;
      } else {
        break;
      }
    }
    if (_pos < src.length && (src[_pos] == 'e' || src[_pos] == 'E')) {
      final expPos = _pos;
      _pos++;
      if (_pos < src.length && (src[_pos] == '+' || src[_pos] == '-')) _pos++;
      if (_pos < src.length && _isDigit(src[_pos])) {
        while (_pos < src.length && _isDigit(src[_pos])) {
          _pos++;
        }
      } else {
        _pos = expPos;
      }
    }
    final raw = src.substring(start, _pos);
    final val = double.tryParse(raw);
    if (val == null) throw UiExprException('非法数字：$raw');
    return _Tok(_TokType.number, raw, val);
  }

  _Tok _readString(String quote) {
    _pos++;
    final buf = StringBuffer();
    while (_pos < src.length && src[_pos] != quote) {
      final c = src[_pos++];
      if (c == r'\' && _pos < src.length) {
        final next = src[_pos++];
        switch (next) {
          case 'n':
            buf.write('\n');
          case 't':
            buf.write('\t');
          case 'r':
            buf.write('\r');
          default:
            buf.write(next);
        }
      } else {
        buf.write(c);
      }
    }
    if (_pos >= src.length) throw const UiExprException('字符串未闭合');
    _pos++;
    final s = buf.toString();
    return _Tok(_TokType.string, s, s);
  }

  _Tok _readTemplate() {
    _pos++; // skip opening `
    final segments = <({bool isExpr, String text})>[];
    final buf = StringBuffer();
    while (_pos < src.length && src[_pos] != '`') {
      final c = src[_pos];
      if (c == r'\' && _pos + 1 < src.length) {
        _pos++;
        final next = src[_pos++];
        switch (next) {
          case 'n':
            buf.write('\n');
          case 't':
            buf.write('\t');
          case 'r':
            buf.write('\r');
          default:
            buf.write(next);
        }
        continue;
      }
      if (c == r'$' && _pos + 1 < src.length && src[_pos + 1] == '{') {
        if (buf.isNotEmpty) {
          segments.add((isExpr: false, text: buf.toString()));
          buf.clear();
        }
        _pos += 2; // skip ${
        final exprStart = _pos;
        var depth = 1;
        String? innerCloseQuote;
        while (_pos < src.length && depth > 0) {
          final ic = src[_pos];
          if (innerCloseQuote != null) {
            if (ic == r'\' && _pos + 1 < src.length) {
              _pos += 2;
              continue;
            }
            if (ic == innerCloseQuote) innerCloseQuote = null;
            _pos++;
            continue;
          }
          final q = _closingQuoteFor(ic);
          if (q != null) {
            innerCloseQuote = q;
            _pos++;
            continue;
          }
          if (ic == '`') {
            // 嵌套模板字面量：递归跳过至匹配反引号
            _readTemplate();
            continue;
          }
          if (ic == '{') {
            depth++;
          } else if (ic == '}') {
            depth--;
            if (depth == 0) break;
          }
          _pos++;
        }
        if (depth != 0) throw const UiExprException('模板插值未闭合');
        final exprText = src.substring(exprStart, _pos).trim();
        if (exprText.isEmpty) throw const UiExprException('模板插值不能为空');
        segments.add((isExpr: true, text: exprText));
        _pos++; // skip }
        continue;
      }
      buf.write(c);
      _pos++;
    }
    if (_pos >= src.length) throw const UiExprException('模板字符串未闭合');
    _pos++; // skip closing `
    if (buf.isNotEmpty) {
      segments.add((isExpr: false, text: buf.toString()));
    }
    if (segments.isEmpty) return const _Tok(_TokType.string, '', '');
    if (segments.length == 1 && !segments.first.isExpr) {
      final s = segments.first.text;
      return _Tok(_TokType.string, s, s);
    }
    return _Tok(_TokType.template, '`...`', segments);
  }

  _Tok _readIdent() {
    final start = _pos;
    while (_pos < src.length && _isIdentPart(src[_pos])) {
      _pos++;
    }
    final raw = src.substring(start, _pos);
    return _Tok(_TokType.ident, raw, raw);
  }
}

sealed class _ExprNode {
  const _ExprNode();
}

class _LitExpr extends _ExprNode {
  const _LitExpr(this.value);
  final Object? value;
}

class _VarExpr extends _ExprNode {
  const _VarExpr(this.name);
  final String name;
}

class _UnaryExpr extends _ExprNode {
  const _UnaryExpr(this.op, this.operand);
  final _TokType op;
  final _ExprNode operand;
}

class _BinaryExpr extends _ExprNode {
  const _BinaryExpr(this.left, this.op, this.right);
  final _ExprNode left;
  final _TokType op;
  final _ExprNode right;
}

class _TernaryExpr extends _ExprNode {
  const _TernaryExpr(this.cond, this.thenBranch, this.elseBranch);
  final _ExprNode cond;
  final _ExprNode thenBranch;
  final _ExprNode elseBranch;
}

class _MemberExpr extends _ExprNode {
  const _MemberExpr(this.target, this.property);
  final _ExprNode target;
  final String property;
}

class _IndexExpr extends _ExprNode {
  const _IndexExpr(this.target, this.index);
  final _ExprNode target;
  final _ExprNode index;
}

class _CallExpr extends _ExprNode {
  const _CallExpr(this.name, this.args);
  final String name;
  final List<_ExprNode> args;
}

class _LambdaExpr extends _ExprNode {
  const _LambdaExpr(this.params, this.body);
  final List<String> params;
  final _ExprNode body;
}

class _ListExpr extends _ExprNode {
  const _ListExpr(this.items);
  final List<_ExprNode> items;
}

class _MapExpr extends _ExprNode {
  const _MapExpr(this.entries);
  final List<(String, _ExprNode)> entries;
}

class _TemplateExpr extends _ExprNode {
  const _TemplateExpr(this.parts);
  final List<_ExprNode> parts;
}

class _Parser {
  _Parser(this.tokens, {required this.maxDepth});
  final List<_Tok> tokens;
  final int maxDepth;
  int _pos = 0;
  int _depth = 0;

  _Tok get peek => tokens[_pos];
  bool get isAtEnd => peek.type == _TokType.eof;

  _Tok _advance() => isAtEnd ? peek : tokens[_pos++];
  bool _match(_TokType t) {
    if (peek.type != t) return false;
    _pos++;
    return true;
  }

  _Tok _expect(_TokType t, String msg) {
    if (peek.type == t) return _advance();
    throw UiExprException(msg);
  }

  T _enter<T>(T Function() fn) {
    if (++_depth > maxDepth) throw const UiExprException('表达式嵌套过深');
    try {
      return fn();
    } finally {
      _depth--;
    }
  }

  _ExprNode parseExpression() => _enter(_parseLambdaOrTernary);

  _ExprNode _parseLambdaOrTernary() {
    // 单参数箭头函数：x => expr
    if (peek.type == _TokType.ident &&
        _pos + 1 < tokens.length &&
        tokens[_pos + 1].type == _TokType.arrow) {
      final param = _advance().lexeme;
      _advance(); // =>
      return _LambdaExpr([param], parseExpression());
    }
    // 多参数箭头函数：(x, i) => expr
    if (peek.type == _TokType.lParen) {
      final saved = _pos;
      final params = _tryParseLambdaParams();
      if (params != null) {
        return _LambdaExpr(params, parseExpression());
      }
      _pos = saved;
    }
    return _parseTernary();
  }

  List<String>? _tryParseLambdaParams() {
    if (!_match(_TokType.lParen)) return null;
    final params = <String>[];
    if (peek.type != _TokType.rParen) {
      while (true) {
        if (peek.type != _TokType.ident) return null;
        params.add(_advance().lexeme);
        if (!_match(_TokType.comma)) break;
      }
    }
    if (!_match(_TokType.rParen)) return null;
    if (!_match(_TokType.arrow)) return null;
    return params;
  }

  _ExprNode _parseTernary() {
    var expr = _parseCoalesce();
    if (_match(_TokType.question)) {
      final thenBranch = parseExpression();
      _expect(_TokType.colon, '三元表达式缺少 :');
      final elseBranch = parseExpression();
      expr = _TernaryExpr(expr, thenBranch, elseBranch);
    }
    return expr;
  }

  _ExprNode _parseCoalesce() {
    var expr = _parseOr();
    while (_match(_TokType.qQ)) {
      expr = _BinaryExpr(expr, _TokType.qQ, _parseOr());
    }
    return expr;
  }

  _ExprNode _parseOr() {
    var expr = _parseAnd();
    while (_match(_TokType.orOr)) {
      expr = _BinaryExpr(expr, _TokType.orOr, _parseAnd());
    }
    return expr;
  }

  _ExprNode _parseAnd() {
    var expr = _parseEquality();
    while (_match(_TokType.andAnd)) {
      expr = _BinaryExpr(expr, _TokType.andAnd, _parseEquality());
    }
    return expr;
  }

  _ExprNode _parseEquality() {
    var expr = _parseComparison();
    while (peek.type == _TokType.eqEq || peek.type == _TokType.bangEq) {
      final op = _advance().type;
      expr = _BinaryExpr(expr, op, _parseComparison());
    }
    return expr;
  }

  _ExprNode _parseComparison() {
    var expr = _parseTerm();
    while (peek.type == _TokType.lt ||
        peek.type == _TokType.ltEq ||
        peek.type == _TokType.gt ||
        peek.type == _TokType.gtEq) {
      final op = _advance().type;
      expr = _BinaryExpr(expr, op, _parseTerm());
    }
    return expr;
  }

  _ExprNode _parseTerm() {
    var expr = _parseFactor();
    while (peek.type == _TokType.plus || peek.type == _TokType.minus) {
      final op = _advance().type;
      expr = _BinaryExpr(expr, op, _parseFactor());
    }
    return expr;
  }

  _ExprNode _parseFactor() {
    var expr = _parsePower();
    while (peek.type == _TokType.star ||
        peek.type == _TokType.slash ||
        peek.type == _TokType.percent) {
      final op = _advance().type;
      expr = _BinaryExpr(expr, op, _parsePower());
    }
    return expr;
  }

  _ExprNode _parsePower() {
    var expr = _parseUnary();
    if (_match(_TokType.starStar)) {
      expr = _BinaryExpr(expr, _TokType.starStar, _parsePower());
    }
    return expr;
  }

  _ExprNode _parseUnary() {
    if (peek.type == _TokType.minus ||
        peek.type == _TokType.plus ||
        peek.type == _TokType.bang) {
      final op = _advance().type;
      return _UnaryExpr(op, _parseUnary());
    }
    return _parsePostfix();
  }

  _ExprNode _parsePostfix() {
    var expr = _parsePrimary();
    while (true) {
      if (_match(_TokType.dot)) {
        final prop = _expect(_TokType.ident, '缺少属性名').lexeme;
        expr = _MemberExpr(expr, prop);
      } else if (_match(_TokType.lBracket)) {
        final idx = parseExpression();
        _expect(_TokType.rBracket, '缺少 ]');
        expr = _IndexExpr(expr, idx);
      } else {
        break;
      }
    }
    return expr;
  }

  _ExprNode _parsePrimary() {
    final t = peek;
    if (t.type == _TokType.number || t.type == _TokType.string) {
      _advance();
      return _LitExpr(t.literal);
    }
    if (t.type == _TokType.template) {
      _advance();
      final segments = t.literal! as List<({bool isExpr, String text})>;
      final parts = <_ExprNode>[];
      final remainingDepth = maxDepth - _depth;
      for (final seg in segments) {
        if (!seg.isExpr) {
          parts.add(_LitExpr(seg.text));
        } else {
          if (remainingDepth <= 0) {
            throw const UiExprException('表达式嵌套过深');
          }
          final subTokens = _Lexer(seg.text).tokenize();
          final subParser = _Parser(subTokens, maxDepth: remainingDepth);
          final expr = subParser.parseExpression();
          if (!subParser.isAtEnd) {
            throw UiExprException('模板插值末尾存在多余符号：${subParser.peek.lexeme}');
          }
          parts.add(expr);
        }
      }
      return _TemplateExpr(parts);
    }
    if (t.type == _TokType.ident) {
      _advance();
      if (t.lexeme == 'true') return const _LitExpr(true);
      if (t.lexeme == 'false') return const _LitExpr(false);
      if (t.lexeme == 'null') return const _LitExpr(null);
      if (t.lexeme == 'pi' || t.lexeme == 'PI') return const _LitExpr(math.pi);
      if (t.lexeme == 'E') return const _LitExpr(math.e);
      if (_match(_TokType.lParen)) {
        final args = <_ExprNode>[];
        if (peek.type != _TokType.rParen) {
          do {
            args.add(parseExpression());
          } while (_match(_TokType.comma));
        }
        _expect(_TokType.rParen, '函数调用缺少 )');
        return _CallExpr(t.lexeme, args);
      }
      return _VarExpr(t.lexeme);
    }
    if (_match(_TokType.lParen)) {
      final inner = parseExpression();
      _expect(_TokType.rParen, '缺少 )');
      return inner;
    }
    if (_match(_TokType.lBracket)) {
      final items = <_ExprNode>[];
      if (peek.type != _TokType.rBracket) {
        do {
          if (peek.type == _TokType.rBracket) break;
          items.add(parseExpression());
        } while (_match(_TokType.comma));
      }
      _expect(_TokType.rBracket, '数组缺少 ]');
      return _ListExpr(items);
    }
    if (_match(_TokType.lBrace)) {
      final entries = <(String, _ExprNode)>[];
      if (peek.type != _TokType.rBrace) {
        do {
          if (peek.type == _TokType.rBrace) break;
          final kTok = peek;
          if (kTok.type != _TokType.ident && kTok.type != _TokType.string) {
            throw const UiExprException('对象字面量键名无效');
          }
          _advance();
          _expect(_TokType.colon, '对象字面量缺少 :');
          final val = parseExpression();
          entries.add((kTok.lexeme, val));
        } while (_match(_TokType.comma));
      }
      _expect(_TokType.rBrace, '对象缺少 }');
      return _MapExpr(entries);
    }
    throw UiExprException('表达式语法错误：${t.lexeme}');
  }
}

class _EvalContext {
  _EvalContext(this.scope, {required this.maxDepth, required this.maxSteps});

  final Map<String, Object?> scope;
  final int maxDepth;
  final int maxSteps;
  int _steps = 0;

  void _step() {
    if (++_steps > maxSteps) {
      throw const UiExprException('表达式求值超出步数上限');
    }
  }

  Object? eval(_ExprNode node, int depth, [Map<String, Object?>? locals]) {
    if (depth > maxDepth) throw const UiExprException('表达式求值深度超限');
    _step();
    final env = locals ?? scope;
    return switch (node) {
      _LitExpr(:final value) => value,
      _VarExpr(:final name) => env[name],
      _UnaryExpr(:final op, :final operand) => _evalUnary(
        op,
        eval(operand, depth + 1, env),
      ),
      _BinaryExpr(:final left, :final op, :final right) => _evalBinary(
        left,
        op,
        right,
        depth + 1,
        env,
      ),
      _TernaryExpr(:final cond, :final thenBranch, :final elseBranch) =>
        _truthy(eval(cond, depth + 1, env))
            ? eval(thenBranch, depth + 1, env)
            : eval(elseBranch, depth + 1, env),
      _MemberExpr(:final target, :final property) => _evalMember(
        eval(target, depth + 1, env),
        property,
      ),
      _IndexExpr(:final target, :final index) => _evalIndex(
        eval(target, depth + 1, env),
        eval(index, depth + 1, env),
      ),
      _ListExpr(:final items) => [
        for (final item in items) eval(item, depth + 1, env),
      ],
      _MapExpr(:final entries) => {
        for (final (k, v) in entries) k: eval(v, depth + 1, env),
      },
      _TemplateExpr(:final parts) => [
        for (final part in parts) _stringify(eval(part, depth + 1, env)),
      ].join(),
      _LambdaExpr() => node,
      _CallExpr(:final name, :final args) => _evalCall(
        name,
        args,
        depth + 1,
        env,
      ),
    };
  }

  Object? _evalUnary(_TokType op, Object? v) {
    return switch (op) {
      _TokType.minus => -_asNum(v),
      _TokType.plus => _asNum(v),
      _TokType.bang => !_truthy(v),
      _ => throw const UiExprException('不支持的一元运算'),
    };
  }

  Object? _evalBinary(
    _ExprNode lNode,
    _TokType op,
    _ExprNode rNode,
    int depth,
    Map<String, Object?> env,
  ) {
    if (op == _TokType.andAnd) {
      final lv = eval(lNode, depth, env);
      return _truthy(lv) ? eval(rNode, depth, env) : lv;
    }
    if (op == _TokType.orOr) {
      final lv = eval(lNode, depth, env);
      return _truthy(lv) ? lv : eval(rNode, depth, env);
    }
    if (op == _TokType.qQ) {
      final lv = eval(lNode, depth, env);
      return lv ?? eval(rNode, depth, env);
    }
    final lv = eval(lNode, depth, env);
    final rv = eval(rNode, depth, env);
    switch (op) {
      case _TokType.plus:
        if (lv is String || rv is String) {
          return '${_stringify(lv)}${_stringify(rv)}';
        }
        return _asNum(lv) + _asNum(rv);
      case _TokType.minus:
        return _asNum(lv) - _asNum(rv);
      case _TokType.star:
        return _asNum(lv) * _asNum(rv);
      case _TokType.slash:
        final denom = _asNum(rv);
        if (denom == 0) return double.nan;
        return _asNum(lv) / denom;
      case _TokType.percent:
        final denom = _asNum(rv);
        if (denom == 0) return double.nan;
        return _asNum(lv) % denom;
      case _TokType.starStar:
        return math.pow(_asNum(lv), _asNum(rv)).toDouble();
      case _TokType.eqEq:
        return _equals(lv, rv);
      case _TokType.bangEq:
        return !_equals(lv, rv);
      case _TokType.lt:
        return _compare(lv, rv) < 0;
      case _TokType.ltEq:
        return _compare(lv, rv) <= 0;
      case _TokType.gt:
        return _compare(lv, rv) > 0;
      case _TokType.gtEq:
        return _compare(lv, rv) >= 0;
      default:
        throw const UiExprException('不支持的二元运算');
    }
  }

  Object? _evalMember(Object? target, String prop) {
    if (target == null) return null;
    if (target is Map) return target[prop];
    if (target is List) {
      if (prop == 'length' || prop == 'count') return target.length.toDouble();
      return [
        for (final item in target.take(UiResourceLimits.maxCollectionItems))
          if (item is Map) item[prop],
      ];
    }
    if (target is String && prop == 'length') return target.length.toDouble();
    return null;
  }

  Object? _evalIndex(Object? target, Object? idx) {
    if (target is List && idx is num) {
      final i = idx.toInt();
      if (i < 0 || i >= target.length) return null;
      return target[i];
    }
    if (target is Map) return target[idx?.toString()];
    return null;
  }

  Object? _evalCall(
    String name,
    List<_ExprNode> argNodes,
    int depth,
    Map<String, Object?> env,
  ) {
    // 高阶集合 / 路径采样函数（接受 lambda）
    switch (name) {
      case 'map':
        return _evalMapFn(argNodes, depth, env);
      case 'filter':
        return _evalFilterFn(argNodes, depth, env);
      case 'sortBy':
        return _evalSortByFn(argNodes, depth, env);
      case 'samplePath':
        return _evalSamplePath(argNodes, depth, env);
      case 'polyline':
        return _evalPolyline(argNodes, depth, env);
    }
    final args = [for (final a in argNodes) eval(a, depth, env)];
    double n(int i, [double fallback = 0]) =>
        i < args.length && args[i] != null ? _asNum(args[i]) : fallback;

    switch (name) {
      // --- 数学 ---
      case 'abs':
        return n(0).abs();
      case 'min':
        if (args.isEmpty) return 0.0;
        return args.map(_asNum).reduce(math.min);
      case 'max':
        if (args.isEmpty) return 0.0;
        return args.map(_asNum).reduce(math.max);
      case 'clamp':
        return n(0).clamp(n(1), n(2)).toDouble();
      case 'round':
        final v = n(0);
        if (!v.isFinite) return v;
        if (args.length >= 2) {
          final f = math.pow(10, n(1).round().clamp(0, 8)).toDouble();
          return (v * f).roundToDouble() / f;
        }
        return v.roundToDouble();
      case 'floor':
        return n(0).isFinite ? n(0).floorToDouble() : n(0);
      case 'ceil':
        return n(0).isFinite ? n(0).ceilToDouble() : n(0);
      case 'trunc':
        return n(0).isFinite ? n(0).truncateToDouble() : n(0);
      case 'sqrt':
        return math.sqrt(n(0));
      case 'pow':
        return math.pow(n(0), n(1)).toDouble();
      case 'exp':
        return math.exp(n(0));
      case 'log':
        return math.log(n(0));
      case 'log10':
        return math.log(n(0)) / math.ln10;
      case 'sin':
        return _cleanZero(math.sin(n(0)));
      case 'cos':
        return _cleanZero(math.cos(n(0)));
      case 'tan':
        final c = _cleanZero(math.cos(n(0)));
        if (c == 0) return double.nan;
        return _cleanZero(math.sin(n(0)) / c);
      case 'asin':
        return math.asin(n(0));
      case 'acos':
        return math.acos(n(0));
      case 'atan':
        return math.atan(n(0));
      case 'atan2':
        return math.atan2(n(0), n(1));
      case 'hypot':
        return math.sqrt(n(0) * n(0) + n(1) * n(1));
      case 'rad':
        return n(0) * math.pi / 180.0;
      case 'deg':
        return n(0) * 180.0 / math.pi;
      case 'isFinite':
        return args.isNotEmpty && args[0] is num && (args[0] as num).isFinite;

      // --- 金融常用 ---
      case 'pmt':
        final r = n(0);
        final nper = n(1);
        final pv = n(2);
        if (nper <= 0) return 0.0;
        if (r.abs() < 1e-12) return pv / nper;
        final q = math.pow(1 + r, nper).toDouble();
        return pv * r * q / (q - 1);
      case 'fv':
        final r = n(0);
        final nper = n(1);
        final pmtVal = n(2);
        final pv = args.length >= 4 ? n(3) : 0.0;
        if (nper <= 0) return pv;
        if (r.abs() < 1e-12) return pmtVal * nper + pv;
        final q = math.pow(1 + r, nper).toDouble();
        return pmtVal * (q - 1) / r + pv * q;

      // --- 格式化 ---
      case 'fixed':
        final v = n(0);
        if (!v.isFinite) return '—';
        final d = n(1, 2).round().clamp(0, 8);
        final clean = v.abs() < 1e-12 ? 0.0 : v;
        return clean.toStringAsFixed(d);
      case 'formatNumber' || 'fmt':
        final v = n(0);
        if (!v.isFinite) return '—';
        final digits = args.length >= 2 ? n(1).round().clamp(0, 6) : 0;
        return _formatThousands(v, digits);
      case 'percent':
        final v = n(0);
        if (!v.isFinite) return '—';
        final d = args.length >= 2 ? n(1).round().clamp(0, 4) : 1;
        return '${(v * 100).toStringAsFixed(d)}%';
      case 'padStart':
        final s = _stringify(args.isNotEmpty ? args[0] : '');
        final len = n(1, 2).round().clamp(0, 64);
        final ch = args.length >= 3 ? _stringify(args[2]) : '0';
        return s.padLeft(len, ch.isEmpty ? '0' : ch);

      // --- 颜色 ---
      case 'rgb':
        final r = n(0).round().clamp(0, 255);
        final g = n(1).round().clamp(0, 255);
        final b = n(2).round().clamp(0, 255);
        return 'rgb($r, $g, $b)';
      case 'hex':
        final r = n(0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
        final g = n(1).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
        final b = n(2).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
        return '#${(r + g + b).toUpperCase()}';
      case 'hsl':
        final h = n(0).round() % 360;
        final s = n(1).round().clamp(0, 100);
        final l = n(2).round().clamp(0, 100);
        return 'hsl($h, $s%, $l%)';

      // --- 绘图路径辅助 ---
      case 'arcPath':
        final cx = n(0), cy = n(1), r = n(2), a0 = n(3), a1 = n(4);
        if ((a1 - a0).abs() < 1e-6 || (a1 - a0).abs() >= 360) return '';
        final r0 = a0 * math.pi / 180.0;
        final r1 = a1 * math.pi / 180.0;
        final sx = cx + r * math.cos(r0);
        final sy = cy - r * math.sin(r0);
        final ex = cx + r * math.cos(r1);
        final ey = cy - r * math.sin(r1);
        final large = (a1 - a0).abs() > 180 ? 1 : 0;
        final sweep = a1 > a0 ? 0 : 1;
        return 'M ${sx.toStringAsFixed(2)} ${sy.toStringAsFixed(2)} '
            'A ${r.toStringAsFixed(2)} ${r.toStringAsFixed(2)} 0 $large $sweep '
            '${ex.toStringAsFixed(2)} ${ey.toStringAsFixed(2)}';

      // --- 字符串与类型 ---
      case 'str':
        return _stringify(args.isNotEmpty ? args[0] : '');
      case 'num':
        return args.isEmpty ? 0.0 : _asNum(args[0]);
      case 'len' || 'count':
        if (args.isEmpty || args[0] == null) return 0.0;
        final a = args[0];
        if (a is List) return a.length.toDouble();
        if (a is String) return a.length.toDouble();
        if (a is Map) return a.length.toDouble();
        return 0.0;
      case 'trim':
        return _stringify(args.isNotEmpty ? args[0] : '').trim();
      case 'lower':
        return _stringify(args.isNotEmpty ? args[0] : '').toLowerCase();
      case 'upper':
        return _stringify(args.isNotEmpty ? args[0] : '').toUpperCase();
      case 'includes' || 'contains':
        if (args.length < 2) return false;
        final a = args[0];
        if (a is List) return a.any((e) => _equals(e, args[1]));
        return _stringify(a).contains(_stringify(args[1]));
      case 'join':
        final list = args.isNotEmpty && args[0] is List
            ? args[0] as List
            : const [];
        final sep = args.length >= 2 ? _stringify(args[1]) : '、';
        return list
            .take(UiResourceLimits.maxCollectionItems)
            .map(_stringify)
            .join(sep);
      case 'split':
        final s = _stringify(args.isNotEmpty ? args[0] : '');
        final sep = args.length >= 2 ? _stringify(args[1]) : ',';
        return s.split(sep).take(UiResourceLimits.maxCollectionItems).toList();
      case 'replace':
        final s = _stringify(args.isNotEmpty ? args[0] : '');
        final from = args.length >= 2 ? _stringify(args[1]) : '';
        final to = args.length >= 3 ? _stringify(args[2]) : '';
        return s.replaceAll(from, to);

      // --- 集合聚合 ---
      case 'range':
        final start = n(0);
        final end = n(1);
        final step = args.length >= 3 ? n(2, 1) : 1.0;
        if (step == 0) throw const UiExprException('range 步长不能为 0');
        final out = <double>[];
        var cur = start;
        while ((step > 0 ? cur <= end : cur >= end) &&
            out.length < UiResourceLimits.maxGeneratedSamples) {
          out.add(cur);
          cur += step;
        }
        return out;
      case 'sum':
        return _aggregateNums(args).fold<double>(0, (a, b) => a + b);
      case 'avg':
        final nums = _aggregateNums(args);
        if (nums.isEmpty) return 0.0;
        return nums.fold<double>(0, (a, b) => a + b) / nums.length;
      case 'minOf':
        final nums = _aggregateNums(args);
        return nums.isEmpty ? 0.0 : nums.reduce(math.min);
      case 'maxOf':
        final nums = _aggregateNums(args);
        return nums.isEmpty ? 0.0 : nums.reduce(math.max);
      case 'pluck':
        if (args.length < 2 || args[0] is! List) return const <Object?>[];
        final field = _stringify(args[1]);
        return [
          for (final item in (args[0] as List).take(
            UiResourceLimits.maxCollectionItems,
          ))
            if (item is Map) item[field],
        ];
      case 'take':
        if (args.isEmpty || args[0] is! List) return const <Object?>[];
        final limit = n(
          1,
          10,
        ).round().clamp(0, UiResourceLimits.maxCollectionItems);
        return (args[0] as List).take(limit).toList();
      case 'slice':
        if (args.isEmpty) return '';
        final a = args[0];
        final start = n(1).round();
        if (a is List) {
          final end = args.length >= 3
              ? n(2).round().clamp(0, a.length)
              : a.length;
          final s = start.clamp(0, a.length);
          if (s >= end) return const <Object?>[];
          return a.sublist(s, end);
        }
        final str = _stringify(a);
        final end = args.length >= 3
            ? n(2).round().clamp(0, str.length)
            : str.length;
        final s = start.clamp(0, str.length);
        return s >= end ? '' : str.substring(s, end);
      case 'at':
        if (args.length < 2 || args[0] is! List) return null;
        final list = args[0] as List;
        final idx = n(1).round();
        return idx >= 0 && idx < list.length ? list[idx] : null;
      default:
        throw UiExprException('未允许的函数：$name');
    }
  }

  List<Object?> _evalMapFn(
    List<_ExprNode> args,
    int depth,
    Map<String, Object?> env,
  ) {
    if (args.length < 2) return const [];
    final listVal = eval(args[0], depth, env);
    if (listVal is! List) return const [];
    final fn = args[1];
    if (fn is! _LambdaExpr) {
      throw const UiExprException('map 第二个参数需为箭头表达式');
    }
    final out = <Object?>[];
    final cap = math.min(listVal.length, UiResourceLimits.maxCollectionItems);
    for (var i = 0; i < cap; i++) {
      final sub = Map<String, Object?>.of(env);
      if (fn.params.isNotEmpty) sub[fn.params[0]] = listVal[i];
      if (fn.params.length >= 2) sub[fn.params[1]] = i.toDouble();
      out.add(eval(fn.body, depth + 1, sub));
    }
    return out;
  }

  List<Object?> _evalFilterFn(
    List<_ExprNode> args,
    int depth,
    Map<String, Object?> env,
  ) {
    if (args.length < 2) return const [];
    final listVal = eval(args[0], depth, env);
    if (listVal is! List) return const [];
    final cap = math.min(listVal.length, UiResourceLimits.maxCollectionItems);
    final fn = args[1];
    if (fn is _LambdaExpr) {
      final out = <Object?>[];
      for (var i = 0; i < cap; i++) {
        final sub = Map<String, Object?>.of(env);
        if (fn.params.isNotEmpty) sub[fn.params[0]] = listVal[i];
        if (fn.params.length >= 2) sub[fn.params[1]] = i.toDouble();
        if (_truthy(eval(fn.body, depth + 1, sub))) out.add(listVal[i]);
      }
      return out;
    }
    if (args.length >= 3) {
      final field = _stringify(eval(args[1], depth, env));
      final expected = eval(args[2], depth, env);
      return [
        for (var i = 0; i < cap; i++)
          if (listVal[i] is Map &&
              _equals((listVal[i] as Map)[field], expected))
            listVal[i],
      ];
    }
    return const [];
  }

  List<Object?> _evalSortByFn(
    List<_ExprNode> args,
    int depth,
    Map<String, Object?> env,
  ) {
    if (args.isEmpty) return const [];
    final listVal = eval(args[0], depth, env);
    if (listVal is! List) return const [];
    final rawList = listVal.take(UiResourceLimits.maxCollectionItems).toList();
    final desc =
        args.length >= 3 &&
        (() {
          final dir = eval(args[2], depth, env);
          return _stringify(dir).toLowerCase() == 'desc' || dir == -1;
        })();

    final keyNode = args.length >= 2 ? args[1] : null;
    if (keyNode is _LambdaExpr) {
      final keyed = <(Object?, Object?)>[];
      for (var i = 0; i < rawList.length; i++) {
        final item = rawList[i];
        final sub = Map<String, Object?>.of(env);
        if (keyNode.params.isNotEmpty) sub[keyNode.params[0]] = item;
        if (keyNode.params.length >= 2) sub[keyNode.params[1]] = i.toDouble();
        keyed.add((item, eval(keyNode.body, depth + 1, sub)));
      }
      keyed.sort((a, b) {
        final c = _compare(a.$2, b.$2);
        return desc ? -c : c;
      });
      return [for (final pair in keyed) pair.$1];
    }

    final field = keyNode == null ? '' : _stringify(eval(keyNode, depth, env));
    rawList.sort((a, b) {
      final va = a is Map && field.isNotEmpty ? a[field] : a;
      final vb = b is Map && field.isNotEmpty ? b[field] : b;
      final c = _compare(va, vb);
      return desc ? -c : c;
    });
    return rawList;
  }

  /// `samplePath(minX, maxX, steps, x => [px, py])` 生成 SVG Path `M x y L ...`。
  String _evalSamplePath(
    List<_ExprNode> args,
    int depth,
    Map<String, Object?> env,
  ) {
    if (args.length < 4) return '';
    final minX = _asNum(eval(args[0], depth, env));
    final maxX = _asNum(eval(args[1], depth, env));
    final steps = _asNum(eval(args[2], depth, env))
        .round()
        .clamp(1, UiResourceLimits.maxGeneratedSamples);
    final fn = args[3];
    if (fn is! _LambdaExpr) {
      throw const UiExprException('samplePath 第四个参数需为箭头表达式');
    }
    final buf = StringBuffer();
    var started = false;
    for (var k = 0; k <= steps; k++) {
      final x = minX + (maxX - minX) * (k / steps);
      final sub = Map<String, Object?>.of(env);
      if (fn.params.isNotEmpty) sub[fn.params[0]] = x;
      if (fn.params.length >= 2) sub[fn.params[1]] = k.toDouble();
      final pt = eval(fn.body, depth + 1, sub);
      if (pt is List && pt.length >= 2) {
        final px = _asNum(pt[0]);
        final py = _asNum(pt[1]);
        if (!px.isFinite || !py.isFinite) {
          started = false;
          continue;
        }
        buf.write(started ? ' L ' : (buf.isEmpty ? 'M ' : ' M '));
        buf.write('${px.toStringAsFixed(1)} ${py.toStringAsFixed(1)}');
        started = true;
      }
    }
    return buf.toString();
  }

  String _evalPolyline(
    List<_ExprNode> args,
    int depth,
    Map<String, Object?> env,
  ) {
    if (args.isEmpty) return '';
    final listVal = eval(args[0], depth, env);
    if (listVal is! List) return '';
    final fn = args.length >= 2 ? args[1] : null;
    final pts = <String>[];
    final cap = math.min(listVal.length, UiResourceLimits.maxGeneratedSamples);
    for (var i = 0; i < cap; i++) {
      Object? pt = listVal[i];
      if (fn is _LambdaExpr) {
        final sub = Map<String, Object?>.of(env);
        if (fn.params.isNotEmpty) sub[fn.params[0]] = pt;
        if (fn.params.length >= 2) sub[fn.params[1]] = i.toDouble();
        pt = eval(fn.body, depth + 1, sub);
      }
      if (pt is List && pt.length >= 2) {
        final px = _asNum(pt[0]);
        final py = _asNum(pt[1]);
        if (px.isFinite && py.isFinite) {
          pts.add('${px.toStringAsFixed(1)},${py.toStringAsFixed(1)}');
        }
      }
    }
    return pts.join(' ');
  }

  List<double> _aggregateNums(List<Object?> args) {
    if (args.isEmpty || args[0] is! List) return const [];
    final list = args[0] as List;
    final field = args.length >= 2 && args[1] != null
        ? _stringify(args[1])
        : null;
    final out = <double>[];
    for (final item in list.take(UiResourceLimits.maxCollectionItems)) {
      final raw = (field != null && item is Map) ? item[field] : item;
      final v = _tryNum(raw);
      if (v != null && v.isFinite) out.add(v);
    }
    return out;
  }

  static double _cleanZero(double v) => v.abs() < 5e-10 ? 0.0 : v;

  static double? _tryNum(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  static double _asNum(Object? v) {
    if (v is num) return v.toDouble();
    if (v is bool) return v ? 1.0 : 0.0;
    if (v is String) return double.tryParse(v.trim()) ?? 0.0;
    return 0.0;
  }

  static bool _truthy(Object? v) {
    if (v == null) return false;
    if (v is bool) return v;
    if (v is num) return v != 0 && !v.isNaN;
    if (v is String) return v.isNotEmpty;
    if (v is List) return v.isNotEmpty;
    if (v is Map) return v.isNotEmpty;
    return true;
  }

  static bool _equals(Object? a, Object? b) {
    if (a == b) return true;
    if (a is num && b is num) return (a - b).abs() < 1e-9;
    return a?.toString() == b?.toString();
  }

  static int _compare(Object? a, Object? b) {
    final na = _tryNum(a);
    final nb = _tryNum(b);
    if (na != null && nb != null) return na.compareTo(nb);
    return _stringify(a).compareTo(_stringify(b));
  }

  static String _stringify(Object? v) {
    if (v == null) return '';
    if (v is double) {
      if (!v.isFinite) return '—';
      if (v == v.truncateToDouble() && v.abs() < 1e15) {
        return v.truncate().toString();
      }
      return v.toString();
    }
    return v.toString();
  }

  static String _formatThousands(double value, int digits) {
    final neg = value < 0;
    final fixed = value.abs().toStringAsFixed(digits);
    final parts = fixed.split('.');
    final intPart = parts[0];
    final buf = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      if (i > 0 && (intPart.length - i) % 3 == 0) buf.write(',');
      buf.write(intPart[i]);
    }
    if (parts.length > 1) {
      buf
        ..write('.')
        ..write(parts[1]);
    }
    return neg ? '−$buf' : buf.toString();
  }
}
