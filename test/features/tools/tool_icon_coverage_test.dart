import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/widgets/icons/icons.dart';
import 'package:phase/features/tools/tool_presentation.dart';

/// 从源码收集内置工具名：`String get name => ...;` 里的字符串字面量，
/// 以及 `static const toolName = '...'`。动态名（MCP 定义名、快照名）不是字面量，
/// 自然不会被收进来。新增工具只要按现有写法声明名字，就会进入本检查。
Set<String> _builtinToolNames() {
  final getter = RegExp(r'String get name =>([^;]*);');
  final constant = RegExp(r"static const (?:String )?toolName = '([a-z_]+)'");
  final literal = RegExp(r"'([a-z][a-z_]*)'");
  final names = <String>{};
  for (final entity in Directory('lib').listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (entity.path.endsWith('.g.dart')) continue;
    final source = entity.readAsStringSync();
    for (final match in getter.allMatches(source)) {
      names.addAll(literal.allMatches(match[1]!).map((m) => m[1]!));
    }
    names.addAll(constant.allMatches(source).map((m) => m[1]!));
  }
  return names;
}

void main() {
  test('每个内置工具都有专属图标，不落到通用工具兜底', () {
    final names = _builtinToolNames();
    // 防止正则失效后集合为空、断言空转。
    expect(names.length, greaterThan(30));
    final fallback = [
      for (final name in names)
        if (identical(ToolPresentation.icon(name), QiaoyueIcons.tool)) name,
    ];
    expect(fallback, isEmpty, reason: '这些工具缺少专属图标：$fallback');
  });

  test('未知工具名落到通用工具图标', () {
    expect(ToolPresentation.icon('not_a_tool'), same(QiaoyueIcons.tool));
  });
}
