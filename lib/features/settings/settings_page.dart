import 'package:flutter/material.dart';

import '../../../core/theme/app_motion.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import 'settings_home_list.dart';
import 'settings_search_results.dart';

/// 设置首页：顶栏标题「设置」，其下固定搜索框，正文为六组实值分组卡片。
///
/// 搜索是本页的一个状态而不是新路由：搜索框获得焦点即进入搜索态，搜索框从顶栏
/// 下方移入顶栏、标题淡出，正文占位随之收起；分组列表淡出上移、结果区轻抬淡入。
/// 返回按钮与系统返回（含预测性返回）先退出搜索态并清空关键词，再次返回才离开。
///
/// 顶栏与正文是两棵子树，顶栏背景会盖住从正文移上来的组件，所以搜索框画在整页
/// 最上层：顶栏标题区与正文各留一个占位，布局后量出两者在本页中的矩形，搜索框在
/// 两者之间插值移动。占位跟随真实布局，返回键宽度、大字号顶栏增高都能对齐。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with SingleTickerProviderStateMixin {
  final _query = TextEditingController();
  final _focus = FocusNode(debugLabel: 'settings-search');
  final _pageKey = GlobalKey();
  final _barSlotKey = GlobalKey();
  final _bodySlotKey = GlobalKey();
  late final AnimationController _search = AnimationController(
    vsync: this,
    duration: AppMotion.contentRise,
    reverseDuration: AppMotion.expansionClose,
  );

  // 搜索框位移与正文占位收起用临界阻尼：不过冲，占位高度不会算成负值。
  late final CurvedAnimation _move = CurvedAnimation(
    parent: _search,
    curve: AppMotion.criticalCurve,
    reverseCurve: AppMotion.criticalReverseCurve,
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
  Rect? _bodyRect;
  Rect? _barRect;
  bool _measureScheduled = false;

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
    _move.dispose();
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

  // 每次构建后量一次两个占位；只有位置真的变了（首帧、旋转、字号变化）才重建。
  // 量的是相对本页根节点的位置，路由转场或预测性返回对整页的变换不影响结果。
  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted) return;
      final page = _pageKey.currentContext?.findRenderObject() as RenderBox?;
      Rect? rectOf(GlobalKey key) {
        final box = key.currentContext?.findRenderObject() as RenderBox?;
        if (page == null || box == null || !box.hasSize) return null;
        return box.localToGlobal(Offset.zero, ancestor: page) & box.size;
      }

      final body = rectOf(_bodySlotKey);
      final bar = rectOf(_barSlotKey);
      if (body != _bodyRect || bar != _barRect) {
        setState(() {
          _bodyRect = body;
          _barRect = bar;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // 依赖尺寸、安全区与字号：它们变化会挪动占位，需要重建后重新测量。
    MediaQuery.sizeOf(context);
    MediaQuery.paddingOf(context);
    MediaQuery.textScalerOf(context);
    _scheduleMeasure();

    // 在 build 中创建一次、动画帧里复用同一实例，逐帧只重绘透明度与位移。
    const home = SettingsHomeList();
    final results = SettingsSearchResults(query: _query.text);
    final bodyRect = _bodyRect;
    final barRect = _barRect;

    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searching) _exitSearch();
      },
      child: Stack(
        key: _pageKey,
        fit: StackFit.expand,
        children: [
          AppScaffold(
            title: '设置',
            titleContent: _BarTitle(slotKey: _barSlotKey, fade: _move),
            body: Column(
              children: [
                // 搜索框在正文中的占位：进入搜索态时随搜索框上移一起收起，
                // 结果区紧贴顶栏。占位本身高度不变，测得的起点位置保持稳定。
                AnimatedBuilder(
                  animation: _move,
                  builder: (context, child) => ClipRect(
                    child: Align(
                      alignment: Alignment.topCenter,
                      heightFactor: 1 - _move.value.clamp(0.0, 1.0),
                      child: child,
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: SizedBox(
                      key: _bodySlotKey,
                      height: 44,
                      width: double.infinity,
                    ),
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
          // 首帧尚未量出占位时不画搜索框，下一帧即出现在正文占位处。
          if (bodyRect != null && barRect != null)
            AnimatedBuilder(
              animation: _move,
              builder: (context, child) => Positioned.fromRect(
                rect: Rect.lerp(bodyRect, barRect, _move.value)!,
                child: child!,
              ),
              // 浮层在 Scaffold 之外，补一层透明 Material 供输入框取用。
              child: Material(
                type: MaterialType.transparency,
                child: QiaoyueSearchBar(
                  key: const ValueKey('settings-search-field'),
                  controller: _query,
                  focusNode: _focus,
                  hintText: '搜索设置',
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 顶栏标题区：「设置」标题 + 搜索框移入后的目标占位（高 44、占满标题区宽度）。
class _BarTitle extends StatelessWidget {
  const _BarTitle({required this.slotKey, required this.fade});

  final GlobalKey slotKey;
  final Animation<double> fade;

  @override
  Widget build(BuildContext context) {
    // 顶栏 titleSpacing 只留 8dp，补足右侧 8dp 让移入的搜索框与正文 16dp 边距对齐。
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [
          SizedBox(key: slotKey, height: 44, width: double.infinity),
          AnimatedBuilder(
            animation: fade,
            // 标题先于搜索框到位淡出，不会和移上来的搜索框叠在一起。
            builder: (context, child) => Opacity(
              opacity: (1 - fade.value * 1.6).clamp(0.0, 1.0),
              child: child,
            ),
            child: Text(
              '设置',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
        ],
      ),
    );
  }
}
