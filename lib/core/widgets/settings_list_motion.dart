import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../theme/app_motion.dart';
import 'app_loading_indicator.dart';

/// 复用路由时钟。滚动新建的列表项读取当前进度，不重播入场或等待计时器。
ListView settingsListView({
  Key? key,
  required EdgeInsetsGeometry padding,
  required List<Widget> children,
}) {
  var index = 0;
  return ListView(
    key: key,
    padding: padding,
    children: [
      for (final child in children)
        if (child is SizedBox && child.child == null)
          child
        else
          SettingsListItem(index: index++, child: child),
    ],
  );
}

class SettingsListItem extends StatefulWidget {
  const SettingsListItem({required this.index, required this.child, super.key});
  final int index;
  final Widget child;

  @override
  State<SettingsListItem> createState() => _SettingsListItemState();
}

class _SettingsListItemState extends State<SettingsListItem> {
  final ProxyAnimation _progress = ProxyAnimation();
  late final Animation<Offset> _position = _progress.drive(
    Tween(begin: const Offset(.12, 0), end: Offset.zero),
  );
  CurvedAnimation? _phase;
  ValueListenable<bool>? _gesture;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final parent =
        route is PageRoute && !route.isFirst && !AppMotion.reduce(context)
        ? route.animation
        : null;
    final gesture = parent == null
        ? null
        : route?.navigator?.userGestureInProgressNotifier;
    if (parent == _phase?.parent && identical(gesture, _gesture)) return;
    _gesture?.removeListener(_syncProgressParent);
    _gesture = gesture;
    _gesture?.addListener(_syncProgressParent);
    _progress.parent = null;
    _phase?.dispose();
    _phase = parent == null
        ? null
        : CurvedAnimation(parent: parent, curve: Curves.linear);
    _updateInterval();
    _syncProgressParent();
  }

  @override
  void didUpdateWidget(SettingsListItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) _updateInterval();
  }

  void _updateInterval() {
    final phase = _phase;
    if (phase == null) return;
    // 限制尾项等待时间，长列表和滚动后返回的页面也能及时退场。
    final rank = widget.index.clamp(0, 5);
    final delay = rank * 32 / AppMotion.pageOpen.inMilliseconds;
    phase.curve = Interval(delay, delay + .60, curve: Curves.easeOutCubic);
    phase.reverseCurve = Interval(
      .28 - rank * .04,
      1 - rank * .04,
      curve: Curves.easeInCubic,
    );
  }

  void _syncProgressParent() {
    final phase = _phase;
    if (phase == null) {
      _progress.parent = null;
      return;
    }
    // 预测性返回手势会把 route.animation 拖向 0；拖动、取消和滑出期间锁定满进度，
    // 避免设置页列表项随手势进度淡出变空白，同时省去过渡期间子项重绘。
    final freeze =
        (_gesture?.value ?? false) ||
        (_progress.parent == kAlwaysCompleteAnimation && phase.isDismissed);
    _progress.parent = freeze ? kAlwaysCompleteAnimation : phase;
  }

  @override
  void dispose() {
    _gesture?.removeListener(_syncProgressParent);
    _progress.parent = null;
    _phase?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_phase == null) return widget.child;
    return FadeTransition(
      opacity: _progress,
      child: SlideTransition(position: _position, child: widget.child),
    );
  }
}

/// 缓存命中时只保留页面自身动效，慢请求在等待期间提供可访问性状态。
class SettingsLoading extends StatelessWidget {
  const SettingsLoading(this.label, {super.key});
  final String label;

  @override
  Widget build(BuildContext context) => Center(
    child: AppDelayedLoadingIndicator(
      loading: true,
      semanticsLabel: label,
      placeholder: Semantics(label: label, liveRegion: true),
    ),
  );
}
