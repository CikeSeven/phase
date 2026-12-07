import 'package:flutter_test/flutter_test.dart';
import 'package:phase/features/tools/shell_command_lexer.dart';

/// (类别, 文本) 序列；普通片段会与相邻空白合并，这里按空白拆开并丢弃空白。
List<(ShellTokenKind, String)> lex(String source) {
  final result = <(ShellTokenKind, String)>[];
  for (final token in ShellCommandLexer.tokenize(source)) {
    final text = source.substring(token.start, token.end);
    if (token.kind != ShellTokenKind.plain) {
      result.add((token.kind, text));
      continue;
    }
    for (final word in text.split(RegExp(r'\s+'))) {
      if (word.isNotEmpty) result.add((token.kind, word));
    }
  }
  return result;
}

void main() {
  test('词元首尾相接覆盖全文', () {
    const source =
        'cd app && FOO=1 flutter test --name="a b" 2>&1 | tee "\$LOG" # 回归';
    final tokens = ShellCommandLexer.tokenize(source);
    expect(tokens.first.start, 0);
    expect(tokens.last.end, source.length);
    for (var i = 1; i < tokens.length; i++) {
      expect(tokens[i].start, tokens[i - 1].end);
    }
  });

  test('管道链中每段首词识别为命令，选项、字符串、变量与运算符各自归类', () {
    expect(
      lex('cd app && FOO=1 flutter test --name="a b" 2>&1 | tee "\$LOG"'),
      [
        (ShellTokenKind.command, 'cd'),
        (ShellTokenKind.plain, 'app'),
        (ShellTokenKind.operator, '&&'),
        (ShellTokenKind.variable, 'FOO'),
        (ShellTokenKind.punctuation, '='),
        (ShellTokenKind.plain, '1'),
        (ShellTokenKind.command, 'flutter'),
        (ShellTokenKind.plain, 'test'),
        (ShellTokenKind.option, '--name'),
        (ShellTokenKind.punctuation, '='),
        (ShellTokenKind.string, '"a b"'),
        (ShellTokenKind.operator, '2>&1'),
        (ShellTokenKind.operator, '|'),
        (ShellTokenKind.command, 'tee'),
        (ShellTokenKind.string, '"'),
        (ShellTokenKind.variable, r'$LOG'),
        (ShellTokenKind.string, '"'),
      ],
    );
  });

  test('包装命令后的首词仍是命令，数字与选项不打断命令位', () {
    expect(lex('sudo timeout --foreground 10 adb devices'), [
      (ShellTokenKind.command, 'sudo'),
      (ShellTokenKind.command, 'timeout'),
      (ShellTokenKind.option, '--foreground'),
      (ShellTokenKind.number, '10'),
      (ShellTokenKind.command, 'adb'),
      (ShellTokenKind.plain, 'devices'),
    ]);
    expect(lex('git log -n 5'), [
      (ShellTokenKind.command, 'git'),
      (ShellTokenKind.plain, 'log'),
      (ShellTokenKind.option, '-n'),
      (ShellTokenKind.number, '5'),
    ]);
  });

  test('命令替换内部重新进入命令位，关键字与注释正确归类', () {
    expect(lex(r'if [ -n "$(git status -s)" ]; then echo dirty; fi # 检查'), [
      (ShellTokenKind.keyword, 'if'),
      (ShellTokenKind.command, '['),
      (ShellTokenKind.option, '-n'),
      (ShellTokenKind.string, '"'),
      (ShellTokenKind.variable, r'$(git status -s)'),
      (ShellTokenKind.string, '"'),
      (ShellTokenKind.plain, ']'),
      (ShellTokenKind.operator, ';'),
      (ShellTokenKind.keyword, 'then'),
      (ShellTokenKind.command, 'echo'),
      (ShellTokenKind.plain, 'dirty'),
      (ShellTokenKind.operator, ';'),
      (ShellTokenKind.keyword, 'fi'),
      (ShellTokenKind.comment, '# 检查'),
    ]);
    expect(lex(r'echo $(date +%s) a#b'), [
      (ShellTokenKind.command, 'echo'),
      (ShellTokenKind.operator, r'$('),
      (ShellTokenKind.command, 'date'),
      (ShellTokenKind.plain, '+%s'),
      (ShellTokenKind.operator, ')'),
      (ShellTokenKind.plain, 'a#b'),
    ]);
  });

  test('重定向目标不是命令；Here 文档正文按目标文件扩展名记录语言', () {
    const source = "cat > lib/app.py <<'EOF'\nprint(\"hi\")\nEOF\nls";
    final tokens = ShellCommandLexer.tokenize(source);
    final body = tokens.singleWhere(
      (t) => t.kind == ShellTokenKind.heredocBody,
    );
    expect(source.substring(body.start, body.end), 'print("hi")\n');
    expect(body.language, 'python');
    expect(lex(source), [
      (ShellTokenKind.command, 'cat'),
      (ShellTokenKind.operator, '>'),
      (ShellTokenKind.plain, 'lib/app.py'),
      (ShellTokenKind.operator, '<<'),
      (ShellTokenKind.heredocMarker, "'EOF'"),
      (ShellTokenKind.heredocBody, 'print("hi")\n'),
      (ShellTokenKind.heredocMarker, 'EOF'),
      (ShellTokenKind.command, 'ls'),
    ]);
  });

  test('解释器读取标准输入时 Here 文档按解释器语言着色，<<- 允许缩进定界符', () {
    const source = 'python3 - <<-PY\n\timport os\n\tPY\necho done';
    final body = ShellCommandLexer.tokenize(source)
        .singleWhere((t) => t.kind == ShellTokenKind.heredocBody);
    expect(body.language, 'python');
    expect(lex(source).last, (ShellTokenKind.plain, 'done'));
  });

  test('未闭合的引号、替换与 Here 文档容错到文本末尾', () {
    for (final source in [
      'echo "unterminated',
      "echo 'open",
      r'echo ${HOME',
      r'echo $(date',
      'cat <<EOF\nno end marker',
      r'echo \',
      r'echo $',
      '2>',
    ]) {
      final tokens = ShellCommandLexer.tokenize(source);
      expect(tokens.last.end, source.length, reason: source);
    }
    expect(ShellCommandLexer.tokenize(''), isEmpty);
  });

  test('续行符不重置命令位，换行后重新进入命令位', () {
    expect(lex('flutter build apk \\\n  --profile\nadb devices'), [
      (ShellTokenKind.command, 'flutter'),
      (ShellTokenKind.plain, 'build'),
      (ShellTokenKind.plain, 'apk'),
      (ShellTokenKind.punctuation, r'\'),
      (ShellTokenKind.option, '--profile'),
      (ShellTokenKind.command, 'adb'),
      (ShellTokenKind.plain, 'devices'),
    ]);
  });
}
