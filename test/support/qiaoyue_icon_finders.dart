import 'package:flutter_test/flutter_test.dart';
import 'package:phase/core/widgets/icons/icons.dart';

/// 按丝线图标定位组件：静态图标比对 `icon`，动效图标比对其静态画面。
extension QiaoyueIconFinders on CommonFinders {
  Finder byQiaoyueIcon(QiaoyueIconData icon, {bool skipOffstage = true}) {
    return byWidgetPredicate(
      (widget) =>
          (widget is QiaoyueIcon && identical(widget.icon, icon)) ||
          (widget is QiaoyueAnimatedIcon && identical(widget.restIcon, icon)),
      description: 'QiaoyueIcon(${icon.name})',
      skipOffstage: skipOffstage,
    );
  }
}
