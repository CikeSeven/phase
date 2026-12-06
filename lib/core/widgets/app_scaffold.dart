import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_spacing.dart';
import '../theme/qiaoyue_colors.dart';
import 'app_background.dart';
import 'app_bottom_bar.dart';
import 'app_card_dialog.dart';
import 'app_dialog.dart';
import 'app_top_bar.dart';
import 'qiaoyue_primitives.dart';

export 'app_top_bar.dart';

/// 巧月页面壳；画布纯色，宽屏限宽 720dp，默认无顶栏底线。
///
/// bottomBar 可传操作内容或 AppBottomBar，安全区和键盘位移只处理一次。
class AppScaffold extends StatelessWidget {
  const AppScaffold({
    required this.title,
    required this.body,
    super.key,
    this.subtitle,
    this.actions = const [],
    this.bottomBar,
    this.floatingActionButton,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.maxBodyWidth = 720,
    this.showAppBarDivider = false,
    this.appBarBottom,
    this.hideAppBarTitle = false,
  }) : assert(maxBodyWidth > 0);

  final String title;
  final Widget body;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? bottomBar;
  final Widget? floatingActionButton;
  final Widget? leading;
  final bool automaticallyImplyLeading;
  final double maxBodyWidth;
  final bool showAppBarDivider;
  final PreferredSizeWidget? appBarBottom;

  /// 设置首页在正文顶部展示 Serif 30 大标题时隐藏顶栏标题。
  final bool hideAppBarTitle;

  @override
  Widget build(BuildContext context) {
    if (ModalRoute.settingsOf(context) is AppCardDialogPage) {
      return AppDialog(
        title: title,
        scrollableContent: true,
        content: SizedBox(
          height: math.min(520, MediaQuery.sizeOf(context).height * .52),
          child: body,
        ),
        actions: [
          ...actions,
          TextButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('关闭'),
          ),
        ],
      );
    }
    final theme = Theme.of(context);
    final qy = context.qy;
    final media = MediaQuery.maybeOf(context);
    final scaler = media?.textScaler ?? TextScaler.noScaling;
    final titleStyle = theme.textTheme.titleLarge;
    final subtitleStyle = theme.textTheme.bodySmall;
    final titleHeight =
        scaler.scale(titleStyle?.fontSize ?? 18) * (titleStyle?.height ?? 1.44);
    final subtitleHeight = subtitle == null || hideAppBarTitle
        ? 0.0
        : scaler.scale(subtitleStyle?.fontSize ?? 12) *
                  (subtitleStyle?.height ?? 1.5) +
              2;
    final bar = bottomBar;

    return AppBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppTopBar(
          toolbarHeight: math.max(
            64,
            titleHeight + subtitleHeight + AppSpacing.l,
          ),
          leading: leading,
          automaticallyImplyLeading: automaticallyImplyLeading,
          showDivider: showAppBarDivider,
          bottom: appBarBottom,
          actions: actions,
          title: hideAppBarTitle
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: subtitleStyle?.copyWith(color: qy.ink2),
                      ),
                    ],
                  ],
                ),
        ),
        body: SafeArea(
          top: false,
          bottom: bar == null,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBodyWidth),
              child: SizedBox.expand(child: body),
            ),
          ),
        ),
        bottomNavigationBar: bar == null
            ? null
            : Padding(
                padding: EdgeInsets.only(bottom: media?.viewInsets.bottom ?? 0),
                child: bar is AppBottomBar || bar is QiaoyueSaveBar
                    ? bar
                    : AppBottomBar(child: bar),
              ),
        floatingActionButton: floatingActionButton,
      ),
    );
  }
}
