/// DESIGN.md §3 的 4dp 网格间距常量，UI 代码只取这里的档位。
abstract final class AppSpacing {
  static const double xs = 4;
  static const double s = 8;
  static const double m = 12;
  static const double l = 16;
  static const double page = 20;
  static const double xl = 24;
  static const double xxl = 32;
  static const double rail = 32;

  /// 消息编排助手丝线轨道宽度与中心 X（对标交互原型：左缘贴近屏边，正文起始 26dp）。
  static const double turnRail = 26;
  static const double turnRailCenterX = 12;
  static const double turnEndStart = 16;
  static const double xxxl = 40;
  static const double section = 48;
}
