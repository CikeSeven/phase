// 巧月丝线图标的静态数据类型。
//
// 输入：`qiaoyue_icons.g.dart` 里由 `tool/generate_icons.dart` 预编译的路径指令；
// 输出：按需解码并缓存的 `Path`（24 网格坐标），供 `QiaoyueIcon` 与动效绘制共用。
// 运行时不解析 SVG：生成脚本已把圆弧、二次曲线与相对坐标统一展开为绝对坐标的
// moveTo / lineTo / cubicTo / close 四种指令。
import 'dart:ui' show Path;

import 'package:flutter/foundation.dart';

/// 路径指令操作码：`0 x y` moveTo，`1 x y` lineTo，`2 x1 y1 x2 y2 x y` cubicTo，`3` close。
abstract final class QiaoyuePathOp {
  static const double moveTo = 0;
  static const double lineTo = 1;
  static const double cubicTo = 2;
  static const double close = 3;
}

/// 一枚丝线图标：描边主体、结（实心菱形）与少量实心填充。
///
/// 实例全部是生成文件里的编译期常量，相等性按身份判断即可。
@immutable
class QiaoyueIconData {
  const QiaoyueIconData(
    this.name,
    this.stroke, {
    this.knot = const <double>[],
    this.fill = const <double>[],
  });

  /// 与数据源 `id` 一致的代码名，也用于调试输出与测试定位。
  final String name;

  /// 描边路径指令（线宽随尺寸取 1.5 / 1.75）。
  final List<double> stroke;

  /// 结的路径指令；可为空，`active` 时单独着茜色。
  final List<double> knot;

  /// 其余实心填充（如罗盘针的一半），跟随图标色。
  final List<double> fill;

  bool get hasKnot => knot.isNotEmpty;

  /// 描边路径（缓存，调用方不得修改）。
  Path get strokePath => _pathsOf(this).stroke;

  /// 结路径（缓存，调用方不得修改）。
  Path get knotPath => _pathsOf(this).knot;

  /// 填充路径（缓存，调用方不得修改）。
  Path get fillPath => _pathsOf(this).fill;

  @override
  String toString() => 'QiaoyueIconData($name)';
}

/// 把生成的指令表解码为 `Path`；遇到未知操作码直接抛错，暴露生成物损坏。
Path decodeQiaoyuePath(List<double> commands) {
  final path = Path();
  var i = 0;
  while (i < commands.length) {
    final op = commands[i];
    if (op == QiaoyuePathOp.moveTo) {
      path.moveTo(commands[i + 1], commands[i + 2]);
      i += 3;
    } else if (op == QiaoyuePathOp.lineTo) {
      path.lineTo(commands[i + 1], commands[i + 2]);
      i += 3;
    } else if (op == QiaoyuePathOp.cubicTo) {
      path.cubicTo(
        commands[i + 1],
        commands[i + 2],
        commands[i + 3],
        commands[i + 4],
        commands[i + 5],
        commands[i + 6],
      );
      i += 7;
    } else if (op == QiaoyuePathOp.close) {
      path.close();
      i += 1;
    } else {
      throw StateError('未知的图标路径操作码 $op（位置 $i）');
    }
  }
  return path;
}

/// 按指令表身份缓存解码结果：同一常量列表在静态图标与动效图层间复用同一个 `Path`。
final Expando<Path> _decoded = Expando<Path>('qiaoyuePath');

/// 解码并缓存一段指令表；空表返回共享的空路径。
Path cachedQiaoyuePath(List<double> commands) {
  if (commands.isEmpty) return _emptyPath;
  return _decoded[commands] ??= decodeQiaoyuePath(commands);
}

final Path _emptyPath = Path();

({Path stroke, Path knot, Path fill}) _pathsOf(QiaoyueIconData icon) => (
  stroke: cachedQiaoyuePath(icon.stroke),
  knot: cachedQiaoyuePath(icon.knot),
  fill: cachedQiaoyuePath(icon.fill),
);
