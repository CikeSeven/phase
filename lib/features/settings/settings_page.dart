import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'settings_home_list.dart';
import 'settings_search_results.dart';

/// 搜索框固定在顶栏下方，只切换下方内容。返回操作由设置路由统一处理。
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
    reverseCurve: AppMotion.criticalReverseCurve,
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

  void _handleFocus() {
    // 有关键词时收起键盘仍保留结果，清除后失焦则恢复原列表和滚动位置。
    _setSearching(_focus.hasFocus || _query.text.isNotEmpty);
  }

  void _setSearching(bool showResults) {
    if (_searching == showResults) return;
    setState(() => _searching = showResults);
    _run(forward: showResults);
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
    final results = SettingsSearchResults(query: _query.text);
    return AppScaffold(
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
              onClear: () {
                _focus.unfocus();
                _setSearching(false);
              },
            ),
          ),
          Expanded(
            child: ClipRect(
              child: AnimatedBuilder(
                animation: _search,
                child: const SettingsHomeList(),
                builder: (context, home) {
                  final fade = _fade.value;
                  final rise = _rise.value;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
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
          ),
        ],
      ),
    );
  }
}
