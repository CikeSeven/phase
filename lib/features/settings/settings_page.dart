import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'settings_home_list.dart';
import 'settings_search_results.dart';

/// 设置首页：顶栏标题「设置」，其下固定搜索框，正文为六组实值分组卡片。
///
/// 搜索是本页的一个状态而不是新路由：搜索框获得焦点即进入搜索态，搜索框原位
/// 不动，分组列表淡出上移、结果区轻抬淡入；返回按钮与系统返回（含预测性返回）
/// 先退出搜索态并清空关键词，再次返回才离开页面。
/// 搜索框不随列表滚动，任何滚动位置都能直接进入搜索；分组列表在搜索态下保持
/// 挂载，退出后滚动位置不丢。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with SingleTickerProviderStateMixin {
  final _query = TextEditingController();
  final _focus = FocusNode(debugLabel: 'settings-search');
  late final AnimationController _search = AnimationController(
    vsync: this,
    duration: AppMotion.contentRise,
    reverseDuration: AppMotion.expansionClose,
  );

  // 正文位移用标准弹簧轻抬；透明度另用夹紧在 0–1 的缓动曲线。
  late final CurvedAnimation _rise = CurvedAnimation(
    parent: _search,
    curve: AppMotion.contentRiseCurve,
    reverseCurve: AppMotion.criticalCurve,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _search,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_handleFocus);
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_handleFocus)
      ..dispose();
    _query.dispose();
    _rise.dispose();
    _fade.dispose();
    _search.dispose();
    super.dispose();
  }

  // 只在获得焦点时进入搜索态；收起键盘（失焦）后仍停留在结果里，由返回退出。
  void _handleFocus() {
    if (_focus.hasFocus && !_searching) {
      setState(() => _searching = true);
      _run(forward: true);
    }
  }

  void _exitSearch() {
    _focus.unfocus();
    _query.clear();
    setState(() => _searching = false);
    _run(forward: false);
  }

  void _run({required bool forward}) {
    if (AppMotion.reduce(context)) {
      _search.value = forward ? 1 : 0;
    } else if (forward) {
      _search.forward();
    } else {
      _search.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 在 build 中创建一次、动画帧里复用同一实例，逐帧只重绘透明度与位移。
    const home = SettingsHomeList();
    final results = SettingsSearchResults(query: _query.text);

    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searching) _exitSearch();
      },
      child: AppScaffold(
        title: '设置',
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: QiaoyueSearchBar(
                key: const ValueKey('settings-search-field'),
                controller: _query,
                focusNode: _focus,
                hintText: '搜索设置',
                onChanged: (_) => setState(() {}),
              ),
            ),
            Expanded(
              child: AnimatedBuilder(
                animation: _search,
                builder: (context, _) {
                  final fade = _fade.value;
                  final rise = _rise.value;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      // 完全进入搜索态后离屏，停掉列表内动画但保留状态与滚动位置。
                      Offstage(
                        offstage: _search.isCompleted,
                        child: TickerMode(
                          enabled: !_search.isCompleted,
                          child: IgnorePointer(
                            ignoring: _searching,
                            child: ExcludeSemantics(
                              excluding: _searching,
                              child: Opacity(
                                opacity: 1 - fade,
                                child: Transform.translate(
                                  offset: Offset(0, -8 * rise),
                                  child: home,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (!_search.isDismissed)
                        IgnorePointer(
                          ignoring: !_searching,
                          child: Opacity(
                            opacity: fade,
                            child: Transform.translate(
                              offset: Offset(0, 16 * (1 - rise)),
                              child: results,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
