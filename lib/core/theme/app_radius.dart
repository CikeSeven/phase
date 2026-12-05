import 'package:flutter/widgets.dart';

/// 巧月风格圆角阶梯（DESIGN.md §3）。
abstract final class AppRadius {
  /// 标签、短徽章、MCP 标牌、行内下拉触发胶囊（8）。
  static const double extraSmall = 8;
  static const double tag = 8;

  /// 代码块、终端、子卡片、图标底块、菜单项、选择片（10）。
  static const double inner = 10;

  /// 按钮、输入框、搜索栏、分段轨道、用户消息、SnackBar（12）。
  static const double small = 12;
  static const double control = 12;
  static const double medium = 12;

  /// 工具展开卡、确认卡、重试卡、设置分组卡、浮层菜单、状态横幅（14）。
  static const double card = 14;
  static const double large = 14;

  /// 底部输入栏、就绪/工作区主卡、浮动保存条、手机截图框（16）。
  static const double panel = 16;

  /// 底部面板顶部、侧栏右侧、对话框（20）。
  static const double extraLarge = 20;
  static const double sheet = 20;

  /// 胶囊与圆形。
  static const double full = 999;

  static const BorderRadius extraSmallAll = BorderRadius.all(
    Radius.circular(extraSmall),
  );
  static const BorderRadius tagAll = extraSmallAll;
  static const BorderRadius innerAll = BorderRadius.all(Radius.circular(inner));
  static const BorderRadius smallAll = BorderRadius.all(Radius.circular(small));
  static const BorderRadius controlAll = smallAll;
  static const BorderRadius mediumAll = smallAll;
  static const BorderRadius cardAll = BorderRadius.all(Radius.circular(card));
  static const BorderRadius largeAll = cardAll;
  static const BorderRadius panelAll = BorderRadius.all(Radius.circular(panel));
  static const BorderRadius extraLargeAll = BorderRadius.all(
    Radius.circular(extraLarge),
  );
  static const BorderRadius sheetAll = extraLargeAll;
  static const BorderRadius fullAll = BorderRadius.all(Radius.circular(full));
}
