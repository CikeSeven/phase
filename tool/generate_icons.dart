// 由图标数据源生成 Dart 常量：tool/icons/qiaoyue_icons.json → lib/core/widgets/icons/qiaoyue_icons.g.dart，
// 并为原生悬浮虚拟屏窗口生成所需的少量图标：→ android/.../display/QiaoyueNativeIcons.g.kt。
// 运行：dart run tool/generate_icons.dart（生成物随源码一起提交）。
//
// 职责：
// - 把 SVG 路径（含相对坐标、H/V、S/Q/T、圆弧）展开为绝对坐标的
//   moveTo / lineTo / cubicTo / close 指令，运行时无需解析 SVG；
// - 校验 id 唯一且是合法 Dart 标识符、结不越出活区、后缀映射不重复、
//   动效关键帧递增且曲线与属性名有效；任何一项不通过即以非零码退出、不写文件。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const _source = 'tool/icons/qiaoyue_icons.json';
const _output = 'lib/core/widgets/icons/qiaoyue_icons.g.dart';
const _nativeOutput =
    'android/app/src/main/kotlin/app/xiangyue/phase/display/QiaoyueNativeIcons.g.kt';

/// 原生悬浮虚拟屏窗口（Kotlin 自绘）用到的图标，与 Flutter 侧同源。
const _nativeIcons = [
  'workbench',
  'exitFullscreen',
  'fullscreen',
  'chevronDown',
  'close',
  'back',
  'home',
];

/// 结必须落在 24 网格的活区内（四周留 1 单位）。
const _liveMin = 1.0;
const _liveMax = 23.0;

const _curves = {
  'linear',
  'out',
  'stroke',
  'standard',
  'inOut',
  'blink',
  'halo',
  'snap',
  'pop',
  'swing',
};
const _properties = {
  'tx',
  'ty',
  'scale',
  'scaleY',
  'rotate',
  'opacity',
  'trimStart',
  'trimEnd',
};
const _reserved = {
  'abstract', 'as', 'assert', 'async', 'await', 'break', 'case', 'catch', //
  'class', 'const', 'continue', 'default', 'do', 'else', 'enum', 'extends',
  'false', 'final', 'finally', 'for', 'if', 'in', 'is', 'new', 'null',
  'return', 'super', 'switch', 'this', 'throw', 'true', 'try', 'var', 'void',
  'while', 'with', 'values', 'fileNames', 'fileSuffixes',
};

final _errors = <String>[];

void main() {
  final raw =
      jsonDecode(File(_source).readAsStringSync()) as Map<String, dynamic>;
  final icons = (raw['icons'] as List).cast<Map<String, dynamic>>();
  final motions = (raw['motions'] as List).cast<Map<String, dynamic>>();

  final out = StringBuffer()
    ..writeln('// GENERATED CODE - DO NOT MODIFY BY HAND.')
    ..writeln('// 来源：$_source；重新生成：dart run tool/generate_icons.dart')
    ..writeln(
      '// 指令编码见 QiaoyuePathOp：0 moveTo · 1 lineTo · 2 cubicTo · 3 close。',
    )
    ..writeln('// dart format off')
    ..writeln()
    ..writeln("import 'qiaoyue_icon_data.dart';")
    ..writeln("import 'qiaoyue_motion_data.dart';")
    ..writeln()
    ..writeln('/// 巧月丝线图标（${icons.length} 枚），分组与设计稿「图标全集」一致。')
    ..writeln('abstract final class QiaoyueIcons {');

  final ids = <String>{};
  final compiled = <String, (List<double>, List<double>, List<double>)>{};
  final names = <String, String>{};
  final suffixes = <String, String>{};
  String? group;
  for (final icon in icons) {
    final id = icon['id'] as String;
    if (!RegExp(r'^[a-z][a-zA-Z0-9]*$').hasMatch(id) ||
        _reserved.contains(id)) {
      _errors.add('非法 id：$id');
    }
    if (!ids.add(id)) _errors.add('重复 id：$id');
    if (icon['group'] != group) {
      group = icon['group'] as String;
      out
        ..writeln()
        ..writeln('  // ── $group ──');
    }
    final stroke = _compile(icon['stroke'] as String? ?? '', id);
    final knot = _compile(icon['knot'] as String? ?? '', '$id.knot');
    final fill = _compile(icon['fill'] as String? ?? '', '$id.fill');
    _checkLiveArea(knot, id);
    compiled[id] = (stroke, knot, fill);
    for (final ext in (icon['ext'] as List? ?? const []).cast<String>()) {
      _registerFileKey(ext, id, names, suffixes);
    }
    out
      ..writeln('  /// ${icon['zh']}：${icon['use']}（替换 ${icon['replaces']}）')
      ..write("  static const $id = QiaoyueIconData('$id', ${_list(stroke)}");
    if (knot.isNotEmpty) out.write(', knot: ${_list(knot)}');
    if (fill.isNotEmpty) out.write(', fill: ${_list(fill)}');
    out.writeln(');');
  }
  out
    ..writeln()
    ..writeln('  /// 全部图标，顺序同数据源。')
    ..writeln(
      '  static const List<QiaoyueIconData> values = [${ids.join(', ')}];',
    )
    ..writeln()
    ..writeln('  /// 完整文件名（小写）→ 图标，先于后缀匹配。')
    ..writeln('  static const Map<String, QiaoyueIconData> fileNames = {')
    ..writeAll(names.entries.map((e) => "    '${e.key}': ${e.value},\n"))
    ..writeln('  };')
    ..writeln()
    ..writeln('  /// 后缀（小写，以 `.` 或 `-` 开头）→ 图标，取最长命中。')
    ..writeln('  static const Map<String, QiaoyueIconData> fileSuffixes = {')
    ..writeAll(suffixes.entries.map((e) => "    '${e.key}': ${e.value},\n"))
    ..writeln('  };')
    ..writeln('}')
    ..writeln()
    ..writeln('/// 巧月动效图标（${motions.length} 组），时长与曲线同设计稿「动效」画板。')
    ..writeln('abstract final class QiaoyueMotions {');

  final motionIds = <String>{};
  for (final motion in motions) {
    final id = motion['id'] as String;
    if (!motionIds.add(id)) _errors.add('重复动效 id：$id');
    final iconId = motion['icon'] as String;
    if (!ids.contains(iconId)) _errors.add('动效 $id 指向不存在的图标 $iconId');
    final kind = motion['kind'] as String;
    if (kind != 'trigger' && kind != 'loop') _errors.add('动效 $id 类型无效：$kind');
    final duration = motion['duration'] as int;
    final layers = (motion['layers'] as List).cast<Map<String, dynamic>>();
    out
      ..writeln()
      ..write(
        "  static const $id = QiaoyueMotion('$id', QiaoyueMotionKind.$kind, $duration, [",
      );
    for (final (index, layer) in layers.indexed) {
      out.write(_layer(layer, '$id[$index]', duration));
      out.write(', ');
    }
    out.write('], icon: QiaoyueIcons.$iconId');
    if (motion['accentKnot'] == true) out.write(', accentKnot: true');
    out.writeln(');');
  }
  out
    ..writeln()
    ..writeln(
      '  static const List<QiaoyueMotion> values = [${motionIds.join(', ')}];',
    )
    ..writeln('}');

  if (_errors.isNotEmpty) {
    stderr.writeln('图标数据源校验失败（${_errors.length} 项）：');
    for (final error in _errors) {
      stderr.writeln('  - $error');
    }
    exitCode = 1;
    return;
  }
  final native = _nativeSource(compiled);
  if (_errors.isNotEmpty) {
    stderr.writeln('原生图标生成失败：${_errors.join('；')}');
    exitCode = 1;
    return;
  }
  File(_output).writeAsStringSync(out.toString());
  File(_nativeOutput).writeAsStringSync(native);
  stdout.writeln('已生成 $_output：${icons.length} 枚图标，${motions.length} 组动效');
  stdout.writeln('已生成 $_nativeOutput：${_nativeIcons.length} 枚原生图标');
}

/// Kotlin 常量：与 Dart 侧同一套指令编码，原生端按 24 网格缩放绘制。
String _nativeSource(
  Map<String, (List<double>, List<double>, List<double>)> compiled,
) {
  String floats(List<double> values) =>
      'floatArrayOf(${values.map((v) => '${_num(v)}f').join(', ')})';
  final out = StringBuffer()
    ..writeln('// GENERATED CODE - DO NOT MODIFY BY HAND.')
    ..writeln('// 来源：$_source；重新生成：dart run tool/generate_icons.dart')
    ..writeln('// 指令编码：0 moveTo · 1 lineTo · 2 cubicTo · 3 close；坐标为 24 网格。')
    ..writeln('package app.xiangyue.phase.display')
    ..writeln()
    ..writeln('/** 原生悬浮虚拟屏窗口用到的巧月丝线图标，与 Flutter 侧 QiaoyueIcons 同源。 */')
    ..writeln('internal object QiaoyueNativeIcons {');
  for (final id in _nativeIcons) {
    final paths = compiled[id];
    if (paths == null) {
      _errors.add('原生图标 $id 不在数据源中');
      continue;
    }
    final (stroke, knot, fill) = paths;
    out.writeln(
      '    val $id = QiaoyueNativeIcon(${floats(stroke)}, ${floats(knot)}, ${floats(fill)})',
    );
  }
  out.writeln('}');
  return out.toString();
}

void _registerFileKey(
  String raw,
  String id,
  Map<String, String> names,
  Map<String, String> suffixes,
) {
  final key = raw.toLowerCase();
  final Map<String, String> target;
  final String normalized;
  if (key.startsWith('*')) {
    target = suffixes;
    normalized = key.substring(1);
  } else if (key.startsWith('.')) {
    target = suffixes;
    normalized = key;
  } else {
    target = names;
    normalized = key;
  }
  final previous = target[normalized];
  if (previous != null) {
    _errors.add('后缀 $raw 同时映射到 $previous 与 $id');
    return;
  }
  target[normalized] = id;
}

String _layer(Map<String, dynamic> layer, String label, int duration) {
  final args = <String>[];
  for (final part in const ['stroke', 'knot', 'fill']) {
    final source = layer[part] as String?;
    if (source != null) {
      args.add('$part: ${_list(_compile(source, '$label.$part'))}');
    }
  }
  if (layer['base'] == true) args.add('base: true');
  final pivot = layer['pivot'] as List?;
  if (pivot != null) {
    args
      ..add('pivotX: ${_num((pivot[0] as num).toDouble())}')
      ..add('pivotY: ${_num((pivot[1] as num).toDouble())}');
  }
  final strokeWidth = layer['strokeWidth'] as num?;
  if (strokeWidth != null) {
    args.add('strokeWidth: ${_num(strokeWidth.toDouble())}');
  }
  if (layer['accent'] == true) args.add('accent: true');
  final tracks = (layer['tracks'] as Map<String, dynamic>?) ?? const {};
  if (tracks.isNotEmpty) {
    final rendered = <String>[];
    for (final entry in tracks.entries) {
      if (!_properties.contains(entry.key)) {
        _errors.add('$label 属性无效：${entry.key}');
      }
      rendered.add(
        'QiaoyueTrack(QiaoyueTrackProperty.${entry.key}, '
        '[${_keys(entry.value as List, '$label.${entry.key}', duration)}])',
      );
    }
    args.add('tracks: [${rendered.join(', ')}]');
  }
  return 'QiaoyueMotionLayer(${args.join(', ')})';
}

String _keys(List raw, String label, int duration) {
  final rendered = <String>[];
  var last = -1;
  for (final key in raw.cast<List>()) {
    final ms = key[0] as int;
    if (ms <= last) _errors.add('$label 关键帧时间未递增：$ms');
    if (ms > duration) _errors.add('$label 关键帧 $ms 超出时长 $duration');
    last = ms;
    final value = _num((key[1] as num).toDouble());
    final curve = key.length > 2 ? key[2] as String : 'linear';
    if (!_curves.contains(curve)) _errors.add('$label 曲线无效：$curve');
    rendered.add(
      curve == 'linear'
          ? 'QiaoyueKeyframe($ms, $value)'
          : 'QiaoyueKeyframe($ms, $value, QiaoyueCurveKind.$curve)',
    );
  }
  if (rendered.isEmpty) _errors.add('$label 没有关键帧');
  return rendered.join(', ');
}

void _checkLiveArea(List<double> commands, String id) {
  for (final (x, y) in _points(commands)) {
    if (x < _liveMin || x > _liveMax || y < _liveMin || y > _liveMax) {
      _errors.add('$id 的结越出活区：(${_num(x)}, ${_num(y)})');
      return;
    }
  }
}

Iterable<(double, double)> _points(List<double> c) sync* {
  var i = 0;
  while (i < c.length) {
    final op = c[i].toInt();
    final count = switch (op) {
      0 || 1 => 2,
      2 => 6,
      _ => 0,
    };
    for (var j = 0; j < count; j += 2) {
      yield (c[i + 1 + j], c[i + 2 + j]);
    }
    i += 1 + count;
  }
}

String _list(List<double> values) => '[${values.map(_num).join(', ')}]';

/// 保留 3 位小数（24 网格下误差 < 0.001dp），去掉多余的 0。
String _num(double value) {
  var text = value.toStringAsFixed(3);
  if (text.contains('.')) {
    text = text
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }
  return text == '-0' ? '0' : text;
}

List<double> _compile(String source, String label) {
  if (source.trim().isEmpty) return const [];
  try {
    return _SvgPathCompiler(source).compile();
  } on FormatException catch (error) {
    _errors.add('$label 路径无法解析：${error.message}');
    return const [];
  }
}

/// 最小 SVG 路径编译器：只输出绝对坐标的 M / L / C / Z。
class _SvgPathCompiler {
  _SvgPathCompiler(this.source);

  final String source;
  final List<double> _out = [];
  int _i = 0;
  double _x = 0, _y = 0, _startX = 0, _startY = 0;
  double? _lastCtrlX, _lastCtrlY;
  double? _lastQuadX, _lastQuadY;

  static final _number = RegExp(r'[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?');

  List<double> compile() {
    String? command;
    while (true) {
      _skip();
      if (_i >= source.length) break;
      final char = source[_i];
      if (RegExp('[MmLlHhVvCcSsQqTtAaZz]').hasMatch(char)) {
        command = char;
        _i++;
      } else if (command == null) {
        throw FormatException('缺少命令字母：$char', source, _i);
      } else if (command == 'M') {
        command = 'L';
      } else if (command == 'm') {
        command = 'l';
      }
      _run(command);
    }
    return _out;
  }

  void _run(String command) {
    final relative = command == command.toLowerCase();
    final ox = relative ? _x : 0.0;
    final oy = relative ? _y : 0.0;
    switch (command.toUpperCase()) {
      case 'M':
        _x = ox + _num();
        _y = oy + _num();
        _startX = _x;
        _startY = _y;
        _out.addAll([0, _x, _y]);
        _resetControls();
      case 'L':
        _lineTo(ox + _num(), oy + _num());
      case 'H':
        _lineTo(ox + _num(), _y);
      case 'V':
        _lineTo(_x, oy + _num());
      case 'C':
        _cubic(
          ox + _num(),
          oy + _num(),
          ox + _num(),
          oy + _num(),
          ox + _num(),
          oy + _num(),
        );
      case 'S':
        final c1x = _lastCtrlX == null ? _x : 2 * _x - _lastCtrlX!;
        final c1y = _lastCtrlY == null ? _y : 2 * _y - _lastCtrlY!;
        _cubic(c1x, c1y, ox + _num(), oy + _num(), ox + _num(), oy + _num());
      case 'Q':
        _quad(ox + _num(), oy + _num(), ox + _num(), oy + _num());
      case 'T':
        final qx = _lastQuadX == null ? _x : 2 * _x - _lastQuadX!;
        final qy = _lastQuadY == null ? _y : 2 * _y - _lastQuadY!;
        _quad(qx, qy, ox + _num(), oy + _num());
      case 'A':
        final rx = _num(), ry = _num(), rotation = _num();
        final large = _flag(), sweep = _flag();
        _arc(rx, ry, rotation, large, sweep, ox + _num(), oy + _num());
      case 'Z':
        _out.add(3);
        _x = _startX;
        _y = _startY;
        _resetControls();
    }
  }

  void _lineTo(double x, double y) {
    _out.addAll([1, x, y]);
    _x = x;
    _y = y;
    _resetControls();
  }

  void _cubic(double x1, double y1, double x2, double y2, double x, double y) {
    _out.addAll([2, x1, y1, x2, y2, x, y]);
    _lastCtrlX = x2;
    _lastCtrlY = y2;
    _lastQuadX = _lastQuadY = null;
    _x = x;
    _y = y;
  }

  void _quad(double qx, double qy, double x, double y) {
    final x0 = _x, y0 = _y;
    _cubic(
      x0 + 2 / 3 * (qx - x0),
      y0 + 2 / 3 * (qy - y0),
      x + 2 / 3 * (qx - x),
      y + 2 / 3 * (qy - y),
      x,
      y,
    );
    _lastCtrlX = _lastCtrlY = null;
    _lastQuadX = qx;
    _lastQuadY = qy;
  }

  void _resetControls() {
    _lastCtrlX = _lastCtrlY = _lastQuadX = _lastQuadY = null;
  }

  /// SVG 1.1 附录 F.6.5：端点参数化转圆心参数化，再按不超过 90° 分段近似为三次曲线。
  void _arc(
    double rx,
    double ry,
    double degrees,
    bool large,
    bool sweep,
    double x2,
    double y2,
  ) {
    final x1 = _x, y1 = _y;
    if (x1 == x2 && y1 == y2) return;
    if (rx == 0 || ry == 0) {
      _lineTo(x2, y2);
      return;
    }
    rx = rx.abs();
    ry = ry.abs();
    final phi = degrees * math.pi / 180;
    final cosPhi = math.cos(phi), sinPhi = math.sin(phi);
    final dx = (x1 - x2) / 2, dy = (y1 - y2) / 2;
    final x1p = cosPhi * dx + sinPhi * dy;
    final y1p = -sinPhi * dx + cosPhi * dy;
    final lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry);
    if (lambda > 1) {
      rx *= math.sqrt(lambda);
      ry *= math.sqrt(lambda);
    }
    final numerator =
        rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p;
    final denominator = rx * rx * y1p * y1p + ry * ry * x1p * x1p;
    final coefficient =
        (large == sweep ? -1 : 1) *
        math.sqrt(math.max(0, numerator / denominator));
    final cxp = coefficient * rx * y1p / ry;
    final cyp = -coefficient * ry * x1p / rx;
    final cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) / 2;
    final cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) / 2;
    double angle(double ux, double uy, double vx, double vy) =>
        math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
    final theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry);
    var delta = angle(
      (x1p - cxp) / rx,
      (y1p - cyp) / ry,
      (-x1p - cxp) / rx,
      (-y1p - cyp) / ry,
    );
    if (!sweep && delta > 0) delta -= 2 * math.pi;
    if (sweep && delta < 0) delta += 2 * math.pi;
    final segments = (delta.abs() / (math.pi / 2) - 1e-9).ceil().clamp(1, 4);
    final step = delta / segments;
    final k = 4 / 3 * math.tan(step / 4);
    (double, double) point(double a) => (
      cx + rx * math.cos(a) * cosPhi - ry * math.sin(a) * sinPhi,
      cy + rx * math.cos(a) * sinPhi + ry * math.sin(a) * cosPhi,
    );
    (double, double) tangent(double a) => (
      -rx * math.sin(a) * cosPhi - ry * math.cos(a) * sinPhi,
      -rx * math.sin(a) * sinPhi + ry * math.cos(a) * cosPhi,
    );
    for (var s = 0; s < segments; s++) {
      final a1 = theta1 + s * step, a2 = a1 + step;
      final (p1x, p1y) = point(a1);
      final (p2x, p2y) = s == segments - 1 ? (x2, y2) : point(a2);
      final (t1x, t1y) = tangent(a1);
      final (t2x, t2y) = tangent(a2);
      _cubic(
        p1x + k * t1x,
        p1y + k * t1y,
        p2x - k * t2x,
        p2y - k * t2y,
        p2x,
        p2y,
      );
    }
    _resetControls();
  }

  void _skip() {
    while (_i < source.length && ' ,\n\t\r'.contains(source[_i])) {
      _i++;
    }
  }

  double _num() {
    _skip();
    final match = _number.matchAsPrefix(source, _i);
    if (match == null) throw FormatException('缺少数值', source, _i);
    _i = match.end;
    return double.parse(match.group(0)!);
  }

  bool _flag() {
    _skip();
    if (_i >= source.length || (source[_i] != '0' && source[_i] != '1')) {
      throw FormatException('圆弧标志位无效', source, _i);
    }
    return source[_i++] == '1';
  }
}
