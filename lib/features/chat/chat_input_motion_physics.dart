/// 聊天输入框「穿针 / 剪线」动效物理参数、弹簧积分器、差异算法与稀疏字形模型。
///
/// 输入：弹簧系数 `(ζ, ω)`、经过时间、前后文本字符串。
/// 输出：无副作用的物理步进值、最小单区间编辑差异及字形数据结构。
/// 副作用：无。
library;

import 'dart:math' as math;

/// 穿针入场与剪线退场动效参数常量（对齐「穿针」与「剪线 v3 跟手」规范）。
abstract final class StitchInputMotionSpec {
  // 弹簧参数 (ζ, ω)，对应 Flutter SpringDescription(mass: 1, stiffness: ω², damping: 2ζω)。
  static const caretZeta = 0.80;
  static const caretOmega = 44.0;
  static const heightZeta = 0.75;
  static const heightOmega = 38.0;
  static const scrollZeta = 1.00;
  static const scrollOmega = 40.0;
  static const enterSlideZeta = 0.80;
  static const enterSlideOmega = 44.0;
  static const enterWidthZeta = 1.00;
  static const enterWidthOmega = 48.0;
  static const deleteWidthZeta = 1.00;
  static const deleteWidthOmega = 52.0;
  static const threadRetractZeta = 1.00;
  static const threadRetractOmega = 32.0;
  static const navTrailZeta = 1.00;
  static const navTrailOmega = 26.0;

  // 时长与偏移常量。
  static const double inLifeMs = 220;
  static const double outLifeMs = 180;
  static const double enterFadeMs = 90;
  static const double enterColorMs = 180;
  static const double enterSlideOffset = 3.0;
  static const double deleteColorMs = 40;
  static const double staggerStepMs = 16;
  static const double staggerMaxSpanMs = 120;
  static const double deleteStaggerStepMs = 10;
  static const double deleteStaggerMaxSpanMs = 80;
  static const int burstIdleMs = 650;
  static const int blinkIdleMs = 500;
  static const int blinkPeriodMs = 530;
  static const double blinkFadeMs = 200;
  static const double placeholderDurationSec = 0.12;
  static const double placeholderSlideOffset = 8.0;

  // 剪线删除退场参数（按 16sp / 24dp 基准定义，渲染时随系统字号等比缩放）。
  static const double snipCutBaselineRatio = 0.38;
  static const double snipCutStroke = 1.0;
  static const double snipCutOvershoot = 1.0;
  static const double snipCutHoldMs = 60;
  static const double snipCutFadeMs = 60;
  static const double snipSplitMs = 150;
  static const double snipLift = 4.5;
  static const double snipUpperTurnDeg = -8.0;
  static const double snipLowerTurnDeg = 6.0;
  static const double snipAmpJitter = 0.12;
  static const double snipFadeMs = 160;
  static const double snipPaintOverflow = 8.0;

  // 长文本场景的硬性性能预算，确保每帧计算复杂度严格有界 O(1)。
  static const int maxActiveEntering = 64;
  static const int maxActiveGhosts = 64;
  static const int maxFullBulkAnimateChars = 64;
  static const int maxBulkTailAnimateChars = 24;
  static const int maxBulkDeleteGhosts = 24;
}

/// 编排模式：输入/删除时直接贴住字宽，点按或方向键移动时使用光标弹簧与尾迹。
enum StitchEditMode { type, nav }

/// 将值夹紧至 `[0, 1]`。
double stitchClamp01(double x) => x < 0 ? 0 : (x > 1 ? 1 : x);

/// 三次缓出曲线，与设计稿 `eo(x)` 一致。
double stitchEaseOutCubic(double x) {
  final c = stitchClamp01(x);
  final inv = 1 - c;
  return 1 - inv * inv * inv;
}

/// 弹簧单位阶跃解析响应（`ms` 为经过毫秒数），与 `SpringDescription(1, ω², 2ζω)` 一致。
double stitchSpringStep(double zeta, double omega, double ms) {
  final t = ms / 1000.0;
  if (t <= 0) return 0;
  if (zeta >= 1) {
    return 1 - math.exp(-omega * t) * (1 + omega * t);
  }
  final wd = omega * math.sqrt(1 - zeta * zeta);
  return 1 -
      math.exp(-zeta * omega * t) *
          (math.cos(wd * t) + (zeta * omega / wd) * math.sin(wd * t));
}

/// 连续一维弹簧积分器（固定最大子步 4ms，防止帧间隔抖动导致发散）。
final class StitchSpring1D {
  StitchSpring1D(double initial) : x = initial, target = initial;

  double x;
  double v = 0;
  double target;

  bool get isSettled => x == target && v == 0;

  void snap(double value) {
    x = value;
    target = value;
    v = 0;
  }

  void step(double zeta, double omega, double dt) {
    if (x == target && v == 0) return;
    final steps = math.max(1, (dt / 0.004).ceil());
    final h = dt / steps;
    final w2 = omega * omega;
    final twoZW = 2 * zeta * omega;
    for (var i = 0; i < steps; i++) {
      final a = -w2 * (x - target) - twoZW * v;
      v += a * h;
      x += v * h;
    }
    if ((x - target).abs() < 0.02 && v.abs() < 0.5) {
      x = target;
      v = 0;
    }
  }
}

/// 一次单区间的最小编辑差异。
final class StitchTextDiff {
  const StitchTextDiff({
    required this.position,
    required this.deletedLength,
    required this.inserted,
  });

  final int position;
  final int deletedLength;
  final String inserted;
}

/// 单遍前后缀扫描求最小编辑差异；文本完全一致时返回 `null`，避免额外整串比较。
StitchTextDiff? computeStitchTextDiff(String a, String b) {
  if (identical(a, b)) return null;
  final aLen = a.length;
  final bLen = b.length;
  final minLen = math.min(aLen, bLen);
  var p = 0;
  while (p < minLen && a.codeUnitAt(p) == b.codeUnitAt(p)) {
    p++;
  }
  if (p == aLen && p == bLen) return null;
  // 避免在 UTF-16 代理对中间切开。
  if (p > 0) {
    final prev = b.codeUnitAt(p - 1);
    if (prev >= 0xD800 && prev <= 0xDBFF) p--;
  }
  var s = 0;
  final maxSuffix = minLen - p;
  while (s < maxSuffix &&
      a.codeUnitAt(aLen - 1 - s) == b.codeUnitAt(bLen - 1 - s)) {
    s++;
  }
  if (s > 0) {
    final first = b.codeUnitAt(bLen - s);
    if (first >= 0xDC00 && first <= 0xDFFF) s--;
  }
  return StitchTextDiff(
    position: p,
    deletedLength: aLen - p - s,
    inserted: b.substring(p, bLen - s),
  );
}

/// 判断单个 UTF-16 码元是否属于不可随意断行的英文/数字词元，O(1) 零分配。
bool isStitchWordCodeUnit(int c) {
  return (c >= 0x41 && c <= 0x5A) || // A-Z
      (c >= 0x61 && c <= 0x7A) || // a-z
      (c >= 0x30 && c <= 0x39) || // 0-9
      c == 0x5F || // _
      c == 0x2E || // .
      c == 0x27 || // '
      c == 0x2019 || // ’
      c == 0x2D; // -
}

/// 判断字符是否属于不可随意断行的连续英文/数字词元，与设计稿 `isWord` 一致。
bool isStitchWordUnit(String ch) =>
    ch.length == 1 && isStitchWordCodeUnit(ch.codeUnitAt(0));

/// 判断文本是否包含非空白字符，零子串分配（避免对超长文本反复调用 `trim()`）。
bool hasNonWhitespaceText(String text) {
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c > 0x20 && c != 0xA0 && c != 0x3000) return true;
    if (c != 0x20 &&
        c != 0x09 &&
        c != 0x0A &&
        c != 0x0D &&
        c != 0x0B &&
        c != 0x0C &&
        c != 0xA0 &&
        c != 0x3000 &&
        text[i].trim().isNotEmpty) {
      return true;
    }
  }
  return false;
}

/// 单个正在入场的活跃字形状态（仅在 220ms 生命周期内存在）。
final class StitchEnteringGlyph {
  StitchEnteringGlyph({
    required this.id,
    required this.offset,
    required this.ch,
    required this.bornMs,
    required this.keepWidth,
    this.width,
  });

  final int id;
  int offset;
  final String ch;
  final double bornMs;

  /// 为 true 时不从 0 重展字宽（用于输入法上屏或超大粘贴尾段）。
  final bool keepWidth;

  /// 已量测的实际字宽；首次绘制前由窗口布局回填，避免估算偏差。
  double? width;

  int get length => ch.length;
}

/// 剪线残影占位宽度比例（`1 → 0`，临界弹簧 ζ=1.00 / ω=52，首帧起动、无过冲）。
double stitchSnipWidthFactor(double ageMs) => stitchClamp01(
  1.0 -
      stitchSpringStep(
        StitchInputMotionSpec.deleteWidthZeta,
        StitchInputMotionSpec.deleteWidthOmega,
        ageMs,
      ),
);

/// 选区删除逐字错峰步长（`min(10, 80 / (n - 1))` ms，6 字共 50ms，24 字约 80ms）。
double stitchDeleteStaggerStep(int count) {
  if (count <= 1) return 0;
  return math.min(
    StitchInputMotionSpec.deleteStaggerStepMs,
    StitchInputMotionSpec.deleteStaggerMaxSpanMs / (count - 1),
  );
}

/// 按残影序号循环输出幅度扰动倍率：`0.88 / 1.00 / 1.12`。
double stitchSnipAmplitude(int seq) =>
    1.0 + ((seq % 3) - 1) * StitchInputMotionSpec.snipAmpJitter;

/// 剪口实线长度：随占位收拢从原字行尾缘外 1dp 向行首缘外 1dp 延伸（全长 `w + 2dp`）。
double stitchSnipCutLength({
  required double width,
  required double widthFactor,
  double scale = 1.0,
}) {
  final overshoot = StitchInputMotionSpec.snipCutOvershoot * scale;
  final cutStart = width * widthFactor - overshoot * (1.0 - widthFactor);
  return width + overshoot - cutStart;
}

/// 剪口透明度：剪口达到 1.5dp 前隐藏，出现后保持 60ms 再线性淡出 60ms。
double stitchSnipCutOpacity({
  required double ageMs,
  required double cutLength,
  double scale = 1.0,
}) {
  if (cutLength < 1.5 * scale) return 0;
  if (ageMs < StitchInputMotionSpec.snipCutHoldMs) return 1;
  return 1.0 -
      stitchClamp01(
        (ageMs - StitchInputMotionSpec.snipCutHoldMs) /
            StitchInputMotionSpec.snipCutFadeMs,
      );
}

/// 判断字素簇是否呈现为彩色 Emoji（退场时保持原色，只走透明度淡出）。
bool isStitchColorEmoji(String ch) {
  if (ch.isEmpty) return false;
  var hasBmpEmoji = false;
  for (final rune in ch.runes) {
    // U+FE0E 显式指定文本形态，按普通字形变色。
    if (rune == 0xFE0E) return false;
    if (rune == 0xFE0F || rune == 0x200D || rune == 0x20E3) return true;
    if (rune >= 0x1F000 && rune <= 0x1FAFF) return true;
    if (_isBmpColorEmojiRune(rune)) hasBmpEmoji = true;
  }
  return hasBmpEmoji;
}

bool _isBmpColorEmojiRune(int r) {
  return (r >= 0x231A && r <= 0x231B) ||
      (r >= 0x23E9 && r <= 0x23F3) ||
      (r >= 0x23F8 && r <= 0x23FA) ||
      (r >= 0x25FD && r <= 0x25FE) ||
      (r >= 0x2614 && r <= 0x2615) ||
      (r >= 0x2648 && r <= 0x2653) ||
      r == 0x267F ||
      r == 0x2693 ||
      r == 0x26A1 ||
      (r >= 0x26AA && r <= 0x26AB) ||
      (r >= 0x26BD && r <= 0x26BE) ||
      (r >= 0x26C4 && r <= 0x26C5) ||
      r == 0x26CE ||
      r == 0x26D4 ||
      r == 0x26EA ||
      (r >= 0x26F2 && r <= 0x26F3) ||
      r == 0x26F5 ||
      r == 0x26FA ||
      r == 0x26FD ||
      r == 0x2705 ||
      (r >= 0x270A && r <= 0x270B) ||
      r == 0x2728 ||
      r == 0x274C ||
      r == 0x274E ||
      (r >= 0x2753 && r <= 0x2755) ||
      r == 0x2757 ||
      (r >= 0x2795 && r <= 0x2797) ||
      r == 0x27B0 ||
      r == 0x27BF ||
      (r >= 0x2B1B && r <= 0x2B1C) ||
      r == 0x2B50 ||
      r == 0x2B55;
}

/// 单个正在剪线退场的删除残影（起刀后 180ms 内存在）。
final class StitchDeletingGhost {
  StitchDeletingGhost({
    required this.id,
    required this.seq,
    required this.anchorOffset,
    required this.ch,
    required this.deadMs,
    this.width,
  });

  final int id;

  /// 单调递增残影序号，用于循环选择 `0.88 / 1.00 / 1.12` 幅度扰动。
  final int seq;

  /// 紧邻的现存文本 UTF-16 偏移：同锚点多个残影按列表顺序自左向右排列，
  /// 紧贴在该偏移处现存字符（或文末）左侧。
  int anchorOffset;
  final String ch;

  /// 本字开始起刀的逻辑时钟（ms）；选区批量删除时可晚于当前时钟以表达逐字错峰。
  final double deadMs;
  double? width;

  /// 已剪开残影在文本内容坐标系中的锁定锚点，避免自动折行回吸导致上下片跳行。
  double? lockedOriginX;
  double? lockedContentBaselineY;
}
