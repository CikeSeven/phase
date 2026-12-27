import 'package:flutter/material.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/icons/icons.dart';

/// 解析生成式 UI 中的语义色令牌与内容色值（#HEX / rgb / hsl）。
///
/// 职责边界：
/// - 输入：DSL 属性中的颜色字符串与当前主题 [QiaoyueColors]
/// - 输出：可直接用于绘制或文本样式的 [Color]
/// - 副作用：无
abstract final class UiColorResolver {
  static Color? resolve(String? raw, QiaoyueColors qy) {
    if (raw == null) return null;
    final key = raw.trim().toLowerCase();
    // evalString 将缺省属性转为空串，只有显式透明色才应覆盖组件的主题色。
    if (key.isEmpty) return null;
    if (key == 'none' || key == 'transparent') {
      return Colors.transparent;
    }

    // 1. 巧月语义令牌与数据色序 c1..c5
    final token = switch (key) {
      'bg' => qy.bg,
      'surface' => qy.surface,
      'user' => qy.user,
      'track' => qy.track,
      'tag' => qy.tag,
      'code' => qy.code,
      'sel' => qy.sel,
      'ink' || 'primary' => qy.ink,
      'ink2' || 'muted' || 'secondary' => qy.ink2,
      'ink3' => qy.ink3,
      'line' || 'border' => qy.line,
      'dashed' => qy.dashed,
      'outline' => qy.outline,
      'thread' => qy.thread,
      'accent' => qy.accent,
      'halo' => qy.halo,
      'err' || 'error' || 'danger' || 'warning' => qy.err,
      'errbg' || 'err_bg' => qy.errBg,
      'ready' || 'success' || 'ok' => qy.ready,
      'readybg' || 'ready_bg' => qy.readyBg,
      'c1' || 'chart1' => qy.chart1,
      'c2' || 'chart2' => qy.chart2,
      'c3' || 'chart3' => qy.chart3,
      'c4' || 'chart4' => qy.chart4,
      'c5' || 'chart5' => qy.chart5,
      _ => null,
    };
    if (token != null) return token;

    // 2. #RGB / #RRGGBB / #AARRGGBB
    if (key.startsWith('#')) {
      return _parseHex(key.substring(1));
    }

    // 3. rgb(r, g, b) / rgba(r, g, b, a)
    if (key.startsWith('rgb')) {
      return _parseRgb(key);
    }

    // 4. hsl(h, s%, l%) / hsla(...)
    if (key.startsWith('hsl')) {
      return _parseHsl(key);
    }

    // 5. 常用内容命名色
    return _namedColors[key];
  }

  /// 将组件 `tone` 语义名映射为前景语义色；`neutral` 或空值返回 null 由调用方取默认墨色。
  static Color? resolveTone(String? raw, QiaoyueColors qy) {
    final key = (raw ?? '').trim().toLowerCase();
    if (key.isEmpty || key == 'neutral' || key == 'default') return null;
    return switch (key) {
      'secondary' || 'muted' || 'ink2' || 'subtle' => qy.ink2,
      'success' || 'ready' || 'positive' || 'ok' || 'up' => qy.ready,
      'warning' ||
      'error' ||
      'err' ||
      'danger' ||
      'negative' ||
      'down' => qy.err,
      'accent' || 'highlight' || 'live' => qy.accent,
      'primary' || 'ink' => qy.ink,
      _ => resolve(raw, qy),
    };
  }

  /// 按数据索引返回巧月数据色序（前 5 类用 c1..c5，第 6 类起回落 ink2）。
  static Color seriesColor(int index, QiaoyueColors qy) {
    final palette = qy.chartColors;
    if (index >= 0 && index < palette.length) return palette[index];
    return qy.ink2;
  }

  static Color? _parseHex(String hex) {
    if (hex.length == 3) {
      final r = int.tryParse(hex[0] * 2, radix: 16);
      final g = int.tryParse(hex[1] * 2, radix: 16);
      final b = int.tryParse(hex[2] * 2, radix: 16);
      if (r != null && g != null && b != null) {
        return Color.fromARGB(255, r, g, b);
      }
      return null;
    }
    if (hex.length == 6) {
      final rgb = int.tryParse(hex, radix: 16);
      if (rgb != null) return Color(0xFF000000 | rgb);
      return null;
    }
    if (hex.length == 8) {
      final argb = int.tryParse(hex, radix: 16);
      if (argb != null) return Color(argb);
      return null;
    }
    return null;
  }

  static Color? _parseRgb(String raw) {
    final m = RegExp(
      r'^rgba?\(\s*([0-9.]+)\s*,\s*([0-9.]+)\s*,\s*([0-9.]+)(?:\s*,\s*([0-9.]+))?\s*\)$',
    ).firstMatch(raw);
    if (m == null) return null;
    final r = double.tryParse(m.group(1)!)?.round().clamp(0, 255);
    final g = double.tryParse(m.group(2)!)?.round().clamp(0, 255);
    final b = double.tryParse(m.group(3)!)?.round().clamp(0, 255);
    final a = m.group(4) == null
        ? 1.0
        : double.tryParse(m.group(4)!)?.clamp(0.0, 1.0);
    if (r == null || g == null || b == null || a == null) return null;
    return Color.fromARGB((a * 255).round(), r, g, b);
  }

  static Color? _parseHsl(String raw) {
    final m = RegExp(
      r'^hsla?\(\s*([0-9.]+)\s*,\s*([0-9.]+)%\s*,\s*([0-9.]+)%(?:\s*,\s*([0-9.]+))?\s*\)$',
    ).firstMatch(raw);
    if (m == null) return null;
    final h = double.tryParse(m.group(1)!);
    final s = double.tryParse(m.group(2)!);
    final l = double.tryParse(m.group(3)!);
    final a = m.group(4) == null
        ? 1.0
        : double.tryParse(m.group(4)!)?.clamp(0.0, 1.0);
    if (h == null || s == null || l == null || a == null) return null;
    return HSLColor.fromAHSL(
      a,
      h % 360,
      (s / 100).clamp(0.0, 1.0),
      (l / 100).clamp(0.0, 1.0),
    ).toColor();
  }

  static const _namedColors = <String, Color>{
    'white': Color(0xFFFFFFFF),
    'black': Color(0xFF000000),
    'red': Color(0xFFC94A38),
    'orange': Color(0xFFD17A22),
    'yellow': Color(0xFFD6A82E),
    'green': Color(0xFF3E7B4F),
    'teal': Color(0xFF1F7A73),
    'blue': Color(0xFF3C61A7),
    'purple': Color(0xFF7B4F9D),
    'gray': Color(0xFF7D786E),
    'grey': Color(0xFF7D786E),
  };
}

/// 将生成式 UI `<Icon name="..." />` 名称统一映射到 [QiaoyueIcons]。
abstract final class UiIconResolver {
  static QiaoyueIconData resolve(String? raw) {
    final key = (raw ?? '').trim().toLowerCase().replaceAll(
      RegExp(r'[-_\s]'),
      '',
    );
    return _map[key] ?? QiaoyueIcons.widget;
  }

  static const _map = <String, QiaoyueIconData>{
    'widget': QiaoyueIcons.widget,
    'ui': QiaoyueIcons.widget,
    'chart': QiaoyueIcons.chart,
    'bar': QiaoyueIcons.chart,
    'line': QiaoyueIcons.chart,
    'table': QiaoyueIcons.table,
    'gauge': QiaoyueIcons.gauge,
    'shapes': QiaoyueIcons.shapes,
    'canvas': QiaoyueIcons.shapes,
    'columns': QiaoyueIcons.columns,
    'list': QiaoyueIcons.list,
    'checklist': QiaoyueIcons.checklist,
    'code': QiaoyueIcons.code,
    'diagram': QiaoyueIcons.diagram,
    'diff': QiaoyueIcons.diff,
    'select': QiaoyueIcons.select,
    'image': QiaoyueIcons.image,
    'gallery': QiaoyueIcons.gallery,
    'history': QiaoyueIcons.history,
    'clock': QiaoyueIcons.localTime,
    'time': QiaoyueIcons.localTime,
    'calendar': QiaoyueIcons.localTime,
    'check': QiaoyueIcons.confirm,
    'success': QiaoyueIcons.success,
    'warning': QiaoyueIcons.warning,
    'caution': QiaoyueIcons.caution,
    'error': QiaoyueIcons.error,
    'info': QiaoyueIcons.note,
    'tip': QiaoyueIcons.tip,
    'important': QiaoyueIcons.important,
    'copy': QiaoyueIcons.copy,
    'close': QiaoyueIcons.close,
    'add': QiaoyueIcons.add,
    'plus': QiaoyueIcons.add,
    'remove': QiaoyueIcons.remove,
    'minus': QiaoyueIcons.remove,
    'delete': QiaoyueIcons.delete,
    'edit': QiaoyueIcons.edit,
    'search': QiaoyueIcons.search,
    'sort': QiaoyueIcons.sort,
    'refresh': QiaoyueIcons.refresh,
    'reset': QiaoyueIcons.resetView,
    'retry': QiaoyueIcons.retry,
    'play': QiaoyueIcons.resume,
    'pause': QiaoyueIcons.pause,
    'stop': QiaoyueIcons.stop,
    'link': QiaoyueIcons.link,
    'external': QiaoyueIcons.externalOpen,
    'download': QiaoyueIcons.download,
    'upload': QiaoyueIcons.upload,
    'install': QiaoyueIcons.install,
    'package': QiaoyueIcons.package,
    'file': QiaoyueIcons.file,
    'folder': QiaoyueIcons.folder,
    'terminal': QiaoyueIcons.terminal,
    'tool': QiaoyueIcons.tool,
    'globe': QiaoyueIcons.globe,
    'web': QiaoyueIcons.webSearch,
    'settings': QiaoyueIcons.settings,
    'lock': QiaoyueIcons.lock,
    'key': QiaoyueIcons.key,
    'bell': QiaoyueIcons.bell,
    'home': QiaoyueIcons.home,
    'send': QiaoyueIcons.send,
    'arrowright': QiaoyueIcons.arrowRight,
    'arrowup': QiaoyueIcons.arrowUp,
    'arrowdown': QiaoyueIcons.arrowDown,
    'chevronright': QiaoyueIcons.chevronRight,
    'chevronleft': QiaoyueIcons.chevronLeft,
    'chevrondown': QiaoyueIcons.chevronDown,
    'chevronup': QiaoyueIcons.chevronUp,
    'more': QiaoyueIcons.more,
    'tabs': QiaoyueIcons.tabs,
    'database': QiaoyueIcons.database,
    'server': QiaoyueIcons.server,
    'cloud': QiaoyueIcons.cloud,
    'cpu': QiaoyueIcons.cpu,
    'memory': QiaoyueIcons.memory,
    'storage': QiaoyueIcons.storage,
    'disk': QiaoyueIcons.storage,
    'shield': QiaoyueIcons.permissionAlert,
    'battery': QiaoyueIcons.battery,
    'phone': QiaoyueIcons.phone,
    'camera': QiaoyueIcons.camera,
  };
}
