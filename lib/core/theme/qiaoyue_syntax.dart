import 'package:flutter/material.dart';

/// 巧月「墨韵」语法高亮色板：代码块、文件读写、Diff 与终端命令共用的词法着色。
///
/// 取色自传统矿植颜料（黛蓝、藤紫、青碧、竹青、琥珀、缃金、檀褐），低饱和、
/// 与素绢 / 墨纸底同属暖调；刻意避开茜色（活跃强调）与赭色（错误）的色相，
/// 不与状态语义混淆。所有词元在对应代码底、Diff 增删底与终端底上对比度 ≥ 4.5:1。
@immutable
class QiaoyueSyntaxPalette {
  const QiaoyueSyntaxPalette._({
    required this.keyword,
    required this.function,
    required this.type,
    required this.string,
    required this.number,
    required this.command,
    required this.meta,
    required this.comment,
    required this.punctuation,
    required this.addition,
    required this.deletion,
  });

  /// 黛蓝：语言关键字、Shell 控制字与管道 / 重定向等运算符。
  final Color keyword;

  /// 藤紫：函数与方法名、变量引用（`$HOME`、`${x}`）。
  final Color function;

  /// 青碧：类型、内建对象、属性键（JSON / YAML / XML 属性）与命令行选项。
  final Color type;

  /// 竹青：字符串、正则与 Here 文档正文。
  final Color string;

  /// 琥珀：数字与字面量常量（`true` / `null`）。
  final Color number;

  /// 缃金：Shell 命令名（每段管道 / 命令链的首词）。
  final Color command;

  /// 檀褐：注解、预处理指令、Shebang 等元信息。
  final Color meta;

  /// 苍灰：注释（斜体）。
  final Color comment;

  /// 标点与分隔符，与次要文字同色以退后。
  final Color punctuation;

  /// 苔：`diff` 语言内的新增行。
  final Color addition;

  /// 赭：`diff` 语言内的删除行。
  final Color deletion;

  /// 素绢：浅色代码底（`code` / `surface` / `addBg` / `errBg`）。
  static const light = QiaoyueSyntaxPalette._(
    keyword: Color(0xFF2F4F8A),
    function: Color(0xFF6B3F87),
    type: Color(0xFF1F6A66),
    string: Color(0xFF4C6B30),
    number: Color(0xFF8A580B),
    command: Color(0xFF7E4C0A),
    meta: Color(0xFF85553A),
    comment: Color(0xFF6B6252),
    punctuation: Color(0xFF5E5A52),
    addition: Color(0xFF2F5A2E),
    deletion: Color(0xFF8A4318),
  );

  /// 墨纸：深色代码底与终端底。
  static const dark = QiaoyueSyntaxPalette._(
    keyword: Color(0xFF8FA6DB),
    function: Color(0xFFBB9EDB),
    type: Color(0xFF7FBAB1),
    string: Color(0xFFA9C585),
    number: Color(0xFFE2B46B),
    command: Color(0xFFEBCF97),
    meta: Color(0xFFCFA083),
    comment: Color(0xFF988E7C),
    punctuation: Color(0xFFB4AA98),
    addition: Color(0xFFA9CF9B),
    deletion: Color(0xFFF0A877),
  );

  /// 终端在浅深模式下均为深色底，统一沿用墨纸色板。
  static const terminal = dark;

  static QiaoyueSyntaxPalette forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static QiaoyueSyntaxPalette of(BuildContext context) =>
      forBrightness(Theme.of(context).brightness);

  /// 映射到 highlight.js 作用域名的样式表；关键字与命令名加粗以建立层次。
  Map<String, TextStyle> buildHighlightTheme() {
    final keywordStyle = TextStyle(color: keyword, fontWeight: FontWeight.w600);
    final functionStyle = TextStyle(color: function);
    final typeStyle = TextStyle(color: type);
    final stringStyle = TextStyle(color: string);
    final numberStyle = TextStyle(color: number);
    final metaStyle = TextStyle(color: meta);
    final commentStyle = TextStyle(color: comment, fontStyle: FontStyle.italic);
    final punctuationStyle = TextStyle(color: punctuation);
    return {
      'keyword': keywordStyle,
      'doctag': keywordStyle,
      'selector-tag': keywordStyle,
      'selector-pseudo': keywordStyle,
      'tag': punctuationStyle,
      'name': keywordStyle,
      'section': keywordStyle,
      'title': functionStyle,
      'title.function': functionStyle,
      'title.function.invoke': functionStyle,
      'selector-id': functionStyle,
      'selector-class': functionStyle,
      'variable': functionStyle,
      'template-variable': functionStyle,
      'subst': functionStyle,
      'type': typeStyle,
      'built_in': typeStyle,
      'title.class': typeStyle,
      'title.class.inherited': typeStyle,
      'attr': typeStyle,
      'attribute': typeStyle,
      'selector-attr': typeStyle,
      'property': typeStyle,
      'string': stringStyle,
      'regexp': stringStyle,
      'char.escape': stringStyle,
      'link': stringStyle,
      'number': numberStyle,
      'literal': numberStyle,
      'symbol': numberStyle,
      'bullet': numberStyle,
      'variable.constant': numberStyle,
      'variable.language': keywordStyle,
      'meta': metaStyle,
      'comment': commentStyle,
      'quote': commentStyle,
      'operator': punctuationStyle,
      'punctuation': punctuationStyle,
      'params': const TextStyle(),
      'addition': TextStyle(color: addition),
      'deletion': TextStyle(color: deletion),
      'strong': const TextStyle(fontWeight: FontWeight.w700),
      'emphasis': const TextStyle(fontStyle: FontStyle.italic),
    };
  }
}
