import 'package:flutter/widgets.dart';

import '../../core/widgets/icons/icons.dart';
import '../../data/models/tool_call_record.dart';
import 'tool_presentation.dart';

/// 工具卡抬头图标：按工具名取专属图标，并按状态接动效。
///
/// - 终端类工具执行中画光标闪烁循环；
/// - 记忆写入、浏览器、点击、手势、滚动类工具在转为成功时播放一次（落结、摆针、涟漪等）；
/// - 其余工具与其余状态画静态图标。
/// 成功触发只在同一张卡片内由「执行中 → 成功」时发生，历史卡片首次出现不播放。
class ToolHeaderIcon extends StatelessWidget {
  const ToolHeaderIcon({
    required this.toolName,
    required this.status,
    this.size = 16,
    this.color,
    super.key,
  });

  final String toolName;
  final ToolCallStatus status;
  final double size;
  final Color? color;

  static QiaoyueMotion? runningMotion(String toolName) => switch (toolName) {
    'shell' || 'android_shell' => QiaoyueMotions.terminal,
    _ => null,
  };

  static QiaoyueMotion? doneMotion(String toolName) => switch (toolName) {
    'write_memory' => QiaoyueMotions.memoryWrite,
    'browser' => QiaoyueMotions.browser,
    'click_node' => QiaoyueMotions.ripple,
    'perform_gestures' => QiaoyueMotions.gesture,
    'scroll' => QiaoyueMotions.scroll,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final icon = ToolPresentation.icon(toolName);
    final loop = status == ToolCallStatus.executing
        ? runningMotion(toolName)
        : null;
    if (loop != null) {
      return QiaoyueAnimatedIcon.loop(
        loop,
        icon: icon,
        size: size,
        color: color,
      );
    }
    final done = doneMotion(toolName);
    if (done != null) {
      return QiaoyueAnimatedIcon.trigger(
        done,
        trigger: status == ToolCallStatus.succeeded ? true : null,
        icon: icon,
        size: size,
        color: color,
      );
    }
    return QiaoyueIcon(icon, size: size, color: color);
  }
}
