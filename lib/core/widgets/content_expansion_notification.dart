import 'package:flutter/widgets.dart';

/// 用户展开或收起内容前，通知阅读区暂停跟底并保留标题（可选）的视觉位置。
class ContentExpansionNotification extends Notification {
  const ContentExpansionNotification({this.anchor});

  final BuildContext? anchor;
}
