import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'workbench_placeholder_tabs.dart';

/// 工作台默认五入口内容区：浏览器、文件管理、终端、虚拟屏、侧问。
///
/// 同时用于「暂无打开标签」的工作台首页与新建空白浏览器标签的内容区，
/// 让用户在任一入口都能一键直达全部工作台能力。
class WorkbenchLauncherBody extends StatelessWidget {
  const WorkbenchLauncherBody({
    required this.onOpenBrowser,
    required this.onOpenFiles,
    required this.onOpenTerminal,
    required this.onOpenSideAsk,
    this.onOpenVirtualDisplay,
    this.browserSubtitle = '访问网页，或实时追看相月操作',
    this.virtualDisplaySubtitle = '独立虚拟屏实时预览，可转为悬浮窗口',
    super.key,
  });

  final VoidCallback onOpenBrowser;
  final VoidCallback onOpenFiles;
  final VoidCallback onOpenTerminal;
  final VoidCallback? onOpenVirtualDisplay;
  final VoidCallback onOpenSideAsk;
  final String browserSubtitle;
  final String virtualDisplaySubtitle;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      key: const ValueKey('workbench-launcher'),
      color: qy.bg,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: WorkbenchSilkThreadIllustration(
                threadColor: qy.thread,
                accentColor: qy.accent,
                bgColor: qy.bg,
                hollowNode: false,
              ),
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '工作台',
                style: QiaoyueTypography.serif(
                  fontSize: 22,
                  height: 30,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '浏览器、文件管理、终端、虚拟屏与侧问均在此处随时切换。',
                style: TextStyle(fontSize: 14, height: 22 / 14, color: qy.ink2),
              ),
            ),
            const SizedBox(height: 14),
            QiaoyueGroupedCard(
              dividerIndent: 62,
              children: [
                QiaoyueSettingsRow(
                  key: const ValueKey('workbench-launcher-browser'),
                  icon: LucideIcons.globe,
                  title: '浏览器',
                  subtitle: browserSubtitle,
                  onTap: onOpenBrowser,
                ),
                QiaoyueSettingsRow(
                  key: const ValueKey('workbench-launcher-files'),
                  icon: LucideIcons.folder,
                  title: '文件管理',
                  subtitle: '浏览、导入与预览当前会话工作区文件',
                  onTap: onOpenFiles,
                ),
                QiaoyueSettingsRow(
                  key: const ValueKey('workbench-launcher-terminal'),
                  icon: LucideIcons.terminal,
                  title: '终端',
                  subtitle: '在当前工作区启动本地 Ubuntu 或远端 SSH 交互终端',
                  onTap: onOpenTerminal,
                ),
                if (onOpenVirtualDisplay != null)
                  QiaoyueSettingsRow(
                    key: const ValueKey('workbench-launcher-virtual-display'),
                    icon: LucideIcons.smartphone,
                    title: '虚拟屏',
                    subtitle: virtualDisplaySubtitle,
                    onTap: onOpenVirtualDisplay!,
                  ),
                QiaoyueSettingsRow(
                  key: const ValueKey('workbench-launcher-sideask'),
                  icon: LucideIcons.messageCircleQuestionMark,
                  title: '侧问',
                  subtitle: '另起独立追问，不打断也不写入主对话',
                  onTap: onOpenSideAsk,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 暂无打开标签时的工作台首页（56dp 顶栏 + 五入口启动区）。
class WorkbenchHomeView extends StatelessWidget {
  const WorkbenchHomeView({
    required this.onCollapse,
    required this.onOpenBrowser,
    required this.onOpenFiles,
    required this.onOpenTerminal,
    required this.onOpenSideAsk,
    this.onOpenVirtualDisplay,
    this.virtualDisplaySubtitle = '独立虚拟屏实时预览，可转为悬浮窗口',
    this.conversationTitle,
    super.key,
  });

  final VoidCallback onCollapse;
  final VoidCallback onOpenBrowser;
  final VoidCallback onOpenFiles;
  final VoidCallback onOpenTerminal;
  final VoidCallback? onOpenVirtualDisplay;
  final VoidCallback onOpenSideAsk;
  final String virtualDisplaySubtitle;
  final String? conversationTitle;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final cleanTitle = conversationTitle?.trim() ?? '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                WorkbenchCollapseIconButton(onPressed: onCollapse),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '工作台',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: QiaoyueTypography.serif(
                          fontSize: 18,
                          height: 24,
                          fontWeight: FontWeight.w600,
                          color: qy.ink,
                        ),
                      ),
                      if (cleanTitle.isNotEmpty)
                        Text(
                          cleanTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 16 / 12,
                            color: qy.ink2,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: qy.line)),
            ),
            child: WorkbenchLauncherBody(
              onOpenBrowser: onOpenBrowser,
              onOpenFiles: onOpenFiles,
              onOpenTerminal: onOpenTerminal,
              onOpenVirtualDisplay: onOpenVirtualDisplay,
              virtualDisplaySubtitle: virtualDisplaySubtitle,
              onOpenSideAsk: onOpenSideAsk,
            ),
          ),
        ),
      ],
    );
  }
}
