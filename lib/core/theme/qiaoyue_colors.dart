import 'package:flutter/material.dart';

/// 巧月风格完整浅色 / 深色语义色令牌。
@immutable
class QiaoyueColors extends ThemeExtension<QiaoyueColors> {
  const QiaoyueColors({
    required this.bg,
    required this.surface,
    required this.user,
    required this.track,
    required this.tag,
    required this.code,
    required this.sel,
    required this.ink,
    required this.inkBtn,
    required this.onInkBtn,
    required this.ink2,
    required this.ink3,
    required this.line,
    required this.dashed,
    required this.outline,
    required this.thread,
    required this.stitch,
    required this.stitchCircle,
    required this.accent,
    required this.onAccent,
    required this.halo,
    required this.haloAlpha,
    required this.shimmerHighlight,
    required this.err,
    required this.errBg,
    required this.errBorder,
    required this.ready,
    required this.readyBg,
    required this.addInk,
    required this.addBg,
    required this.delInk,
    required this.term,
    required this.termInk,
    required this.termDim,
    required this.termLine,
    required this.termPrompt,
    required this.disBg,
    required this.disFg,
    required this.scrim,
    required this.ringTrack,
    required this.knotDash,
    required this.shadow,
    required this.snackBg,
    required this.snackFg,
    required this.chart1,
    required this.chart2,
    required this.chart3,
    required this.chart4,
    required this.chart5,
  });

  /// 画布底色（素绢 / 墨纸）。
  final Color bg;

  /// 卡片、输入栏、侧栏、底板、弹窗、输入框表面色。
  final Color surface;

  /// 用户消息块底色。
  final Color user;

  /// 分段轨道、图标底块、中性标签底色。
  final Color track;

  /// 能力标签与轻量徽章底色。
  final Color tag;

  /// 代码块、搜索栏、行内下拉胶囊底色。
  final Color code;

  /// 选中行底色。
  final Color sel;

  /// 主文字与主图标色（墨）。
  final Color ink;

  /// 常规主按钮底色（墨）。
  final Color inkBtn;

  /// 墨色按钮及深色 SnackBar 上的前景文字色。
  final Color onInkBtn;

  /// 次要文字、副标题、元信息色（对比度 ≥ 4.5:1）。
  final Color ink2;

  /// 三级正文、工具摘要与标签文字色。
  final Color ink3;

  /// 卡片、分组框、输入框、浮层边框色。
  final Color line;

  /// 卡片内行间虚线、表格分割虚线色。
  final Color dashed;

  /// 次按钮描边、底板拖动杆、未选单选框/关闭开关轨道色。
  final Color outline;

  /// 已完成丝线与已完成节点色。
  final Color thread;

  /// 针脚条阅读段填充色（浅色同 thread，深色略提亮以保证墨纸底可读）。
  final Color stitch;

  /// 针脚条思考空心圆描边色。
  final Color stitchCircle;

  /// 茜色：仅用于进行中丝线/节点、确认操作与激活态。
  final Color accent;

  /// 茜色主按钮与激活开关滑块上的文字/前景色。
  final Color onAccent;

  /// 茜晕：活跃结呼吸晕、倒计时底色、命中高亮底色。
  final Color halo;

  /// 半透明茜晕：手势落点圆环外晕。
  final Color haloAlpha;

  /// 进行中文案微光扫光高光色（accent → shimmerHighlight → accent）。
  final Color shimmerHighlight;

  /// 赭色：错误、警告、危险操作文字与浅色危险主按钮底色。
  final Color err;

  /// 赭底：错误横幅、中断重试卡、危险图标底、Diff 删除行底。
  final Color errBg;

  /// 赭描边：错误卡/横幅边框、次级危险按钮边框。
  final Color errBorder;

  /// 苔色：就绪/已连接状态文字与圆点。
  final Color ready;

  /// 苔底：就绪/已连接状态徽章底色。
  final Color readyBg;

  /// Diff 新增行文字色（苔）。
  final Color addInk;

  /// Diff 新增行底色（苔底）。
  final Color addBg;

  /// Diff 删除行文字色。
  final Color delInk;

  /// 终端容器底色。
  final Color term;

  /// 终端标准输出文字色。
  final Color termInk;

  /// 终端次要元信息色。
  final Color termDim;

  /// 终端内分隔线色。
  final Color termLine;

  /// 终端提示符与运行中标记色。
  final Color termPrompt;

  /// 禁用控件底色。
  final Color disBg;

  /// 禁用控件前景色。
  final Color disFg;

  /// 模态遮罩色。
  final Color scrim;

  /// 上下文容量圆环未占轨道色。
  final Color ringTrack;

  /// 断线虚线与重试虚线结描边色。
  final Color knotDash;

  /// 浮层与浮动保存条阴影色。
  final Color shadow;

  /// SnackBar 底色。
  final Color snackBg;

  /// SnackBar 文字与关闭图标色。
  final Color snackFg;

  /// 数据色序 1（黛）：图形主系列。
  final Color chart1;

  /// 数据色序 2（琥）：图形次系列。
  final Color chart2;

  /// 数据色序 3（碧）：图形第三系列。
  final Color chart3;

  /// 数据色序 4（藤）：图形第四系列。
  final Color chart4;

  /// 数据色序 5（竹）：图形第五系列。
  final Color chart5;

  /// 按序分配的五色数据色序（第 6 类并入「其他」使用 ink2）。
  List<Color> get chartColors => [chart1, chart2, chart3, chart4, chart5];

  static const light = QiaoyueColors(
    bg: Color(0xFFF6F1E7),
    surface: Color(0xFFFFFCF6),
    user: Color(0xFFEDE4D3),
    track: Color(0xFFEDE4D3),
    tag: Color(0xFFEDE4D3),
    code: Color(0xFFF3EDE1),
    sel: Color(0xFFF3EDE1),
    ink: Color(0xFF1F2328),
    inkBtn: Color(0xFF1F2328),
    onInkBtn: Color(0xFFFFFCF6),
    ink2: Color(0xFF5E5A52),
    ink3: Color(0xFF3F3B34),
    line: Color(0xFFE3DACB),
    dashed: Color(0xFFD8CDB9),
    outline: Color(0xFFD3C8B4),
    thread: Color(0xFFD9A2A9),
    stitch: Color(0xFFD9A2A9),
    stitchCircle: Color(0xFFC98F97),
    accent: Color(0xFFB83A4B),
    onAccent: Color(0xFFFFFFFF),
    halo: Color(0xFFF3DCDF),
    haloAlpha: Color(0x33B83A4B),
    shimmerHighlight: Color(0xFFEFA9B3),
    err: Color(0xFF9C4F1E),
    errBg: Color(0xFFF6E3D3),
    errBorder: Color(0xFFE9C7AA),
    ready: Color(0xFF2F5A2E),
    readyBg: Color(0xFFE4EEDC),
    addInk: Color(0xFF2F5A2E),
    addBg: Color(0xFFE4EEDC),
    delInk: Color(0xFF8A4318),
    term: Color(0xFF22201C),
    termInk: Color(0xFFEDE7DA),
    termDim: Color(0xFF9A9387),
    termLine: Color(0xFF34302A),
    termPrompt: Color(0xFFE58A96),
    disBg: Color(0xFFECE4D5),
    disFg: Color(0xFF8C8476),
    scrim: Color(0x571F2328),
    ringTrack: Color(0xFFE8DFCF),
    knotDash: Color(0xFFA89A82),
    shadow: Color(0x1F1F2328),
    snackBg: Color(0xFF1F2328),
    snackFg: Color(0xFFFFFCF6),
    chart1: Color(0xFF3C61A7),
    chart2: Color(0xFFAF711F),
    chart3: Color(0xFF008879),
    chart4: Color(0xFF854F9C),
    chart5: Color(0xFF5A8A3D),
  );

  static const dark = QiaoyueColors(
    bg: Color(0xFF17140F),
    surface: Color(0xFF211D17),
    user: Color(0xFF2A251E),
    track: Color(0xFF2A251E),
    tag: Color(0xFF2A251E),
    code: Color(0xFF1D1A14),
    sel: Color(0xFF1D1A14),
    ink: Color(0xFFEFE8DA),
    inkBtn: Color(0xFFEFE8DA),
    onInkBtn: Color(0xFF17140F),
    ink2: Color(0xFFB4AA98),
    ink3: Color(0xFFD9D1C2),
    line: Color(0xFF3A3328),
    dashed: Color(0xFF4A4236),
    outline: Color(0xFF5A4C3B),
    thread: Color(0xFF7A4D53),
    stitch: Color(0xFF9A6A70),
    stitchCircle: Color(0xFF9A6A70),
    accent: Color(0xFFE0707E),
    onAccent: Color(0xFF2A0F14),
    halo: Color(0xFF3A2226),
    haloAlpha: Color(0x47E0707E),
    shimmerHighlight: Color(0xFFF6C2C9),
    err: Color(0xFFF0A877),
    errBg: Color(0xFF2E2117),
    errBorder: Color(0xFF5A3D27),
    ready: Color(0xFFA9CF9B),
    readyBg: Color(0xFF1F2A1D),
    addInk: Color(0xFFA9CF9B),
    addBg: Color(0xFF1F2A1D),
    delInk: Color(0xFFF0A877),
    term: Color(0xFF0F0D0A),
    termInk: Color(0xFFE9E4D8),
    termDim: Color(0xFF8C8372),
    termLine: Color(0xFF262119),
    termPrompt: Color(0xFFE0707E),
    disBg: Color(0xFF2A251E),
    disFg: Color(0xFF8C8372),
    scrim: Color(0x80000000),
    ringTrack: Color(0xFF3A3328),
    knotDash: Color(0xFF8A7A63),
    shadow: Color(0x59000000),
    snackBg: Color(0xFFEFE8DA),
    snackFg: Color(0xFF17140F),
    chart1: Color(0xFF6D92D6),
    chart2: Color(0xFFC68B39),
    chart3: Color(0xFF23A28C),
    chart4: Color(0xFFA66BB9),
    chart5: Color(0xFF74A658),
  );

  @override
  QiaoyueColors copyWith({
    Color? bg,
    Color? surface,
    Color? user,
    Color? track,
    Color? tag,
    Color? code,
    Color? sel,
    Color? ink,
    Color? inkBtn,
    Color? onInkBtn,
    Color? ink2,
    Color? ink3,
    Color? line,
    Color? dashed,
    Color? outline,
    Color? thread,
    Color? stitch,
    Color? stitchCircle,
    Color? accent,
    Color? onAccent,
    Color? halo,
    Color? haloAlpha,
    Color? shimmerHighlight,
    Color? err,
    Color? errBg,
    Color? errBorder,
    Color? ready,
    Color? readyBg,
    Color? addInk,
    Color? addBg,
    Color? delInk,
    Color? term,
    Color? termInk,
    Color? termDim,
    Color? termLine,
    Color? termPrompt,
    Color? disBg,
    Color? disFg,
    Color? scrim,
    Color? ringTrack,
    Color? knotDash,
    Color? shadow,
    Color? snackBg,
    Color? snackFg,
    Color? chart1,
    Color? chart2,
    Color? chart3,
    Color? chart4,
    Color? chart5,
  }) {
    return QiaoyueColors(
      bg: bg ?? this.bg,
      surface: surface ?? this.surface,
      user: user ?? this.user,
      track: track ?? this.track,
      tag: tag ?? this.tag,
      code: code ?? this.code,
      sel: sel ?? this.sel,
      ink: ink ?? this.ink,
      inkBtn: inkBtn ?? this.inkBtn,
      onInkBtn: onInkBtn ?? this.onInkBtn,
      ink2: ink2 ?? this.ink2,
      ink3: ink3 ?? this.ink3,
      line: line ?? this.line,
      dashed: dashed ?? this.dashed,
      outline: outline ?? this.outline,
      thread: thread ?? this.thread,
      stitch: stitch ?? this.stitch,
      stitchCircle: stitchCircle ?? this.stitchCircle,
      accent: accent ?? this.accent,
      onAccent: onAccent ?? this.onAccent,
      halo: halo ?? this.halo,
      haloAlpha: haloAlpha ?? this.haloAlpha,
      shimmerHighlight: shimmerHighlight ?? this.shimmerHighlight,
      err: err ?? this.err,
      errBg: errBg ?? this.errBg,
      errBorder: errBorder ?? this.errBorder,
      ready: ready ?? this.ready,
      readyBg: readyBg ?? this.readyBg,
      addInk: addInk ?? this.addInk,
      addBg: addBg ?? this.addBg,
      delInk: delInk ?? this.delInk,
      term: term ?? this.term,
      termInk: termInk ?? this.termInk,
      termDim: termDim ?? this.termDim,
      termLine: termLine ?? this.termLine,
      termPrompt: termPrompt ?? this.termPrompt,
      disBg: disBg ?? this.disBg,
      disFg: disFg ?? this.disFg,
      scrim: scrim ?? this.scrim,
      ringTrack: ringTrack ?? this.ringTrack,
      knotDash: knotDash ?? this.knotDash,
      shadow: shadow ?? this.shadow,
      snackBg: snackBg ?? this.snackBg,
      snackFg: snackFg ?? this.snackFg,
      chart1: chart1 ?? this.chart1,
      chart2: chart2 ?? this.chart2,
      chart3: chart3 ?? this.chart3,
      chart4: chart4 ?? this.chart4,
      chart5: chart5 ?? this.chart5,
    );
  }

  @override
  QiaoyueColors lerp(ThemeExtension<QiaoyueColors>? other, double t) {
    if (other is! QiaoyueColors) return this;
    return QiaoyueColors(
      bg: Color.lerp(bg, other.bg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      user: Color.lerp(user, other.user, t)!,
      track: Color.lerp(track, other.track, t)!,
      tag: Color.lerp(tag, other.tag, t)!,
      code: Color.lerp(code, other.code, t)!,
      sel: Color.lerp(sel, other.sel, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkBtn: Color.lerp(inkBtn, other.inkBtn, t)!,
      onInkBtn: Color.lerp(onInkBtn, other.onInkBtn, t)!,
      ink2: Color.lerp(ink2, other.ink2, t)!,
      ink3: Color.lerp(ink3, other.ink3, t)!,
      line: Color.lerp(line, other.line, t)!,
      dashed: Color.lerp(dashed, other.dashed, t)!,
      outline: Color.lerp(outline, other.outline, t)!,
      thread: Color.lerp(thread, other.thread, t)!,
      stitch: Color.lerp(stitch, other.stitch, t)!,
      stitchCircle: Color.lerp(stitchCircle, other.stitchCircle, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      halo: Color.lerp(halo, other.halo, t)!,
      haloAlpha: Color.lerp(haloAlpha, other.haloAlpha, t)!,
      shimmerHighlight: Color.lerp(
        shimmerHighlight,
        other.shimmerHighlight,
        t,
      )!,
      err: Color.lerp(err, other.err, t)!,
      errBg: Color.lerp(errBg, other.errBg, t)!,
      errBorder: Color.lerp(errBorder, other.errBorder, t)!,
      ready: Color.lerp(ready, other.ready, t)!,
      readyBg: Color.lerp(readyBg, other.readyBg, t)!,
      addInk: Color.lerp(addInk, other.addInk, t)!,
      addBg: Color.lerp(addBg, other.addBg, t)!,
      delInk: Color.lerp(delInk, other.delInk, t)!,
      term: Color.lerp(term, other.term, t)!,
      termInk: Color.lerp(termInk, other.termInk, t)!,
      termDim: Color.lerp(termDim, other.termDim, t)!,
      termLine: Color.lerp(termLine, other.termLine, t)!,
      termPrompt: Color.lerp(termPrompt, other.termPrompt, t)!,
      disBg: Color.lerp(disBg, other.disBg, t)!,
      disFg: Color.lerp(disFg, other.disFg, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
      ringTrack: Color.lerp(ringTrack, other.ringTrack, t)!,
      knotDash: Color.lerp(knotDash, other.knotDash, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      snackBg: Color.lerp(snackBg, other.snackBg, t)!,
      snackFg: Color.lerp(snackFg, other.snackFg, t)!,
      chart1: Color.lerp(chart1, other.chart1, t)!,
      chart2: Color.lerp(chart2, other.chart2, t)!,
      chart3: Color.lerp(chart3, other.chart3, t)!,
      chart4: Color.lerp(chart4, other.chart4, t)!,
      chart5: Color.lerp(chart5, other.chart5, t)!,
    );
  }
}

/// 巧月排版工具：衬线标题、等宽代码与等宽数字。
abstract final class QiaoyueTypography {
  static const serifFallback = <String>[
    'Noto Serif SC',
    'Noto Serif CJK SC',
    'Source Han Serif SC',
    'Songti SC',
    'serif',
  ];

  static const monoFallback = <String>[
    'JetBrains Mono',
    'Roboto Mono',
    'monospace',
  ];

  static const tabularFeatures = <FontFeature>[FontFeature.tabularFigures()];

  static TextStyle serif({
    required double fontSize,
    required double height,
    FontWeight fontWeight = FontWeight.w600,
    Color? color,
    double? letterSpacing,
  }) => TextStyle(
    fontFamily: 'serif',
    fontFamilyFallback: serifFallback,
    fontSize: fontSize,
    height: height / fontSize,
    fontWeight: fontWeight,
    color: color,
    letterSpacing: letterSpacing,
  );

  static TextStyle mono({
    double fontSize = 12,
    double height = 18,
    FontWeight fontWeight = FontWeight.w400,
    Color? color,
    bool tabular = true,
  }) => TextStyle(
    fontFamily: 'monospace',
    fontFamilyFallback: monoFallback,
    fontSize: fontSize,
    height: height / fontSize,
    fontWeight: fontWeight,
    color: color,
    fontFeatures: tabular ? tabularFeatures : null,
  );
}

extension QiaoyueColorsContext on BuildContext {
  QiaoyueColors get qy {
    final theme = Theme.of(this);
    return theme.extension<QiaoyueColors>() ??
        (theme.brightness == Brightness.dark
            ? QiaoyueColors.dark
            : QiaoyueColors.light);
  }
}

extension QiaoyueColorsTheme on ThemeData {
  QiaoyueColors get qy =>
      extension<QiaoyueColors>() ??
      (brightness == Brightness.dark
          ? QiaoyueColors.dark
          : QiaoyueColors.light);
}
