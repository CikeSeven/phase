import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_motion.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/conversation.dart';
import '../../../data/models/conversation_search_result.dart';
import '../../../data/models/project.dart';
import '../projects/create_project_dialog.dart';
import '../projects/project_navigation.dart';
import '../projects/project_providers.dart';
import '../settings/theme_mode_controller.dart';
import 'chat_controller.dart';
import 'conversation_action_menu.dart';
import 'conversation_group_section.dart';
import 'conversation_groups.dart';
import 'conversation_search_result_tile.dart';
import 'conversation_tile.dart';
import 'sidebar_mode.dart';

/// 巧月会话侧栏：宽 `min(屏宽 × 88%, 344dp)`、`surface` 底色、右侧 20dp 圆角与 1dp `line` 描边、
/// 分段切换「聊天 / 项目」、墨色「新会话」、可折叠时间分组列表（置顶 / 今天 / 昨天 / 最近 7 天 / 最近 30 天 / 按月）、
/// 底部深色开关与设置入口。
class ConversationDrawer extends ConsumerStatefulWidget {
  const ConversationDrawer({
    required this.width,
    this.open = true,
    this.openListenable,
    this.animateIntro = false,
    this.consumeAnimateIntro,
    this.onNewConversation,
    this.onOpenConversation,
    this.onOpenSearchHit,
    this.onOpenProject,
    this.onDuplicatedConversation,
    super.key,
  });

  final double width;
  final bool open;

  /// 可选的侧栏打开状态监听源；仅在手势回调中读取，避免侧栏开关重建整个侧栏树。
  final ValueListenable<bool>? openListenable;

  /// 仅在侧栏首次打开时为 true，触发列表 24ms 错峰入场（上限 14 项）。
  final bool animateIntro;

  /// 挂载时消费一次首次入场标记，避免依赖页面 setState 切换 [animateIntro]。
  final bool Function()? consumeAnimateIntro;
  final VoidCallback? onNewConversation;
  final FutureOr<void> Function(Conversation)? onOpenConversation;
  final void Function(ConversationSearchHit hit, String query)? onOpenSearchHit;
  final ValueChanged<String>? onOpenProject;
  final ValueChanged<String>? onDuplicatedConversation;

  @override
  ConsumerState<ConversationDrawer> createState() => _ConversationDrawerState();
}

class _ConversationDrawerState extends ConsumerState<ConversationDrawer>
    with SingleTickerProviderStateMixin {
  final _chatSearch = TextEditingController();
  final _projectSearch = TextEditingController();
  final _chatScroll = ScrollController();
  final _projectScroll = ScrollController();
  Timer? _searchDebounce;
  String _debouncedChatQuery = '';
  late final AnimationController _overscroll = AnimationController.unbounded(
    vsync: this,
    value: 0,
  );
  int? _dragPointer;
  Offset _dragStart = Offset.zero;
  bool _overscrollingRight = false;
  bool _projectTabAnimated = false;
  bool _animateIntro = false;
  bool _openingConversation = false;
  // 记录本次侧栏打开后用户主动折叠/展开过的分组，手动展开时不叠加首次入场错峰滑入。
  final Set<String> _toggledGroups = <String>{};

  void _toggleGroup(String groupId) {
    _toggledGroups.add(groupId);
    ref.read(sidebarCollapsedGroupsControllerProvider.notifier).toggle(groupId);
  }

  bool get _isOpen => widget.openListenable?.value ?? widget.open;

  @override
  void initState() {
    super.initState();
    _animateIntro = widget.consumeAnimateIntro?.call() ?? widget.animateIntro;
  }

  @override
  void didUpdateWidget(covariant ConversationDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.consumeAnimateIntro == null &&
        oldWidget.animateIntro != widget.animateIntro) {
      _animateIntro = widget.animateIntro;
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _overscroll.dispose();
    _chatSearch.dispose();
    _projectSearch.dispose();
    _chatScroll.dispose();
    _projectScroll.dispose();
    super.dispose();
  }

  void _onChatSearchChanged(String value) {
    final trimmed = value.trim();
    _searchDebounce?.cancel();
    if (trimmed.isEmpty) {
      setState(() => _debouncedChatQuery = '');
      return;
    }
    setState(() {});
    _searchDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      if (_debouncedChatQuery != trimmed) {
        setState(() => _debouncedChatQuery = trimmed);
      }
    });
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_isOpen || AppMotion.reduce(context)) return;
    _dragPointer = event.pointer;
    _dragStart = event.position;
    _overscrollingRight = false;
    _overscroll.stop();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _dragPointer || !_isOpen) return;
    final dx = event.position.dx - _dragStart.dx;
    final dy = (event.position.dy - _dragStart.dy).abs();
    // 严格对应 Spec-Motion：向右越界按 0.15 倍跟手，上限 24dp。
    if (dx > 8 && dx > dy * 1.2) {
      _overscrollingRight = true;
      _overscroll.value = math.min(24.0, (dx - 8) * 0.15);
    } else if (_overscrollingRight && dx <= 0) {
      _overscrollingRight = false;
      _overscroll.value = 0;
    }
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _dragPointer) return;
    _dragPointer = null;
    if (_overscroll.value.abs() < 0.1) {
      _overscroll.value = 0;
      return;
    }
    _overscroll.animateWith(
      SpringSimulation(
        AppMotion.standardSpring,
        _overscroll.value,
        0,
        0,
        snapToEnd: true,
      ),
    );
  }

  void _close() {
    FocusScope.of(context).unfocus();
    Scaffold.of(context).closeDrawer();
  }

  void _openProject(String id) {
    _close();
    final open = widget.onOpenProject;
    if (open != null) {
      open(id);
    } else {
      context.push('/projects/$id');
    }
  }

  Future<void> _createProject() async {
    final project = await showCreateProjectDialog(context);
    if (!mounted || project == null) return;
    _openProject(project.id);
  }

  Future<void> _openConversation(Conversation conversation) async {
    final active = ref.read(activeConversationProvider);
    if (active.conversationId == conversation.id &&
        active.projectId == conversation.projectId) {
      _close();
      return;
    }
    if (_openingConversation) return;
    _openingConversation = true;
    try {
      // 先在侧栏静息展开态完成会话切换与新画面首帧绘制，再收起侧栏：
      // 这样推压层能在收起前冻结单张 GPU 纹理，避免抽屉关闭中途撕裂与重光栅化中文字形导致卡顿。
      final open = widget.onOpenConversation;
      if (open != null) {
        await open(conversation);
      } else {
        await ref
            .read(chatControllerProvider.notifier)
            .openConversation(conversation.id);
      }
      if (!mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      _close();
    } catch (error) {
      if (!mounted) return;
      _close();
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '打开会话失败，重试'),
        ),
      );
    } finally {
      _openingConversation = false;
    }
  }

  Future<void> _openSearchHit(
    ConversationSearchHit hit,
    String rawQuery,
  ) async {
    _close();
    final callback = widget.onOpenSearchHit;
    if (callback != null) {
      callback(hit, rawQuery);
      return;
    }
    final conv = hit.conversation;
    if (conv.projectId case final projectId?) {
      unawaited(
        openProjectConversation(
          context,
          ref,
          projectId,
          conversationId: conv.id,
          messageId: hit.matchedMessageId,
          query: rawQuery,
        ),
      );
      return;
    }
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .openConversationAndReveal(
            conv.id,
            messageId: hit.matchedMessageId,
            query: rawQuery,
          );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '打开会话失败，重试'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final mode = ref.watch(sidebarModeControllerProvider);
    final isChat = mode == SidebarMode.chat;
    final search = isChat ? _chatSearch : _projectSearch;
    final rawQuery = search.text.trim();
    final query = rawQuery.toLowerCase();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fullScreen = widget.width >= MediaQuery.sizeOf(context).width - 0.5;
    final radius = fullScreen
        ? BorderRadius.zero
        : const BorderRadius.horizontal(
            right: Radius.circular(AppRadius.sheet),
          );

    final reduced = AppMotion.reduce(context);
    final slivers = isChat
        ? _chatSlivers(
            ref.watch(standaloneConversationsProvider),
            rawQuery,
            query,
          )
        : _projectSlivers(ref.watch(projectsProvider), query);

    final actionControls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: FilledButton.icon(
            style: AppControlStyle.inkPrimary(context, compact: true),
            onPressed: isChat
                ? () {
                    ref
                        .read(chatControllerProvider.notifier)
                        .startNewConversation();
                    _close();
                    widget.onNewConversation?.call();
                  }
                : _createProject,
            icon: const Icon(LucideIcons.plus, size: 17),
            label: AnimatedSwitcher(
              duration: reduced ? Duration.zero : AppMotion.effects,
              child: Text(
                isChat ? '新会话' : '新建项目',
                key: ValueKey(isChat ? 'new-chat' : 'new-project'),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: QiaoyueSearchBar(
            key: ValueKey(isChat ? 'conversation-search' : 'project-search'),
            controller: search,
            hintText: isChat ? '搜索标题或消息内容' : '搜索项目',
            onChanged: isChat ? _onChatSearchChanged : (_) => setState(() {}),
            onClear: isChat ? () => _onChatSearchChanged('') : null,
          ),
        ),
      ],
    );

    return Drawer(
      width: widget.width,
      elevation: 0,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: radius),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerEnd,
        onPointerCancel: _onPointerEnd,
        child: AnimatedBuilder(
          animation: _overscroll,
          builder: (context, child) => Transform.translate(
            offset: Offset(_overscroll.value, 0),
            child: child,
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 左侧 28dp 延伸裙边，向右越界阻尼拉拽或弹簧回弹时不露左缝。
              Positioned(
                left: -28,
                top: 0,
                bottom: 0,
                width: 28,
                child: ColoredBox(color: qy.surface),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  boxShadow: [
                    BoxShadow(
                      color: qy.shadow,
                      blurRadius: 32,
                      offset: const Offset(8, 0),
                    ),
                  ],
                ),
                child: Material(
                  color: qy.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: radius,
                    side: fullScreen
                        ? BorderSide.none
                        : BorderSide(color: qy.line),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SafeArea(
                    child: LayoutBuilder(
                      builder: (context, drawerConstraints) {
                        // 常规高度固定顶栏（对照 Prototype.dc.html），极矮横屏仅保留标题与分段器固定避免溢出。
                        final pinActions = drawerConstraints.maxHeight >= 460;
                        final pane = CustomScrollView(
                          key: ValueKey(
                            isChat
                                ? 'conversation-drawer-scroll'
                                : 'project-drawer-scroll',
                          ),
                          controller: isChat ? _chatScroll : _projectScroll,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [
                            if (!pinActions)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    12,
                                    8,
                                  ),
                                  child: actionControls,
                                ),
                              ),
                            ...slivers,
                          ],
                        );
                        return Column(
                          children: [
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                16,
                                14,
                                12,
                                pinActions ? 8 : 10,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          '相月',
                                          style: QiaoyueTypography.serif(
                                            fontSize: 22,
                                            height: 30,
                                            fontWeight: FontWeight.w600,
                                            color: qy.ink,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '关闭侧栏',
                                        onPressed: _close,
                                        icon: Icon(
                                          LucideIcons.x,
                                          size: 20,
                                          color: qy.ink2,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Padding(
                                    padding: const EdgeInsets.only(right: 4),
                                    child: QiaoyueSegmentedControl<SidebarMode>(
                                      key: const ValueKey('sidebar-mode-tabs'),
                                      value: mode,
                                      options: const [
                                        (value: SidebarMode.chat, label: '聊天'),
                                        (
                                          value: SidebarMode.projects,
                                          label: '项目',
                                        ),
                                      ],
                                      onChanged: (next) => ref
                                          .read(
                                            sidebarModeControllerProvider
                                                .notifier,
                                          )
                                          .select(next),
                                    ),
                                  ),
                                  if (pinActions) ...[
                                    const SizedBox(height: 12),
                                    actionControls,
                                  ],
                                ],
                              ),
                            ),
                            Expanded(
                              // 隔离列表滚动与错峰入场动画，避免每帧牵连外层侧栏 32dp 阴影重绘。
                              child: RepaintBoundary(
                                child: ClipRect(
                                  child: AnimatedSwitcher(
                                    duration: reduced
                                        ? Duration.zero
                                        : AppMotion.contentRise,
                                    reverseDuration: Duration.zero,
                                    switchInCurve: Curves.linear,
                                    layoutBuilder: (current, _) =>
                                        current ?? const SizedBox.shrink(),
                                    transitionBuilder: (child, animation) {
                                      if (reduced) return child;
                                      final fromX = isChat ? -16.0 : 16.0;
                                      return AnimatedBuilder(
                                        animation: animation,
                                        child: child,
                                        builder: (context, inner) {
                                          final t = AppMotion.contentRiseCurve
                                              .transform(animation.value);
                                          final opacity = Curves.easeOut
                                              .transform(
                                                (animation.value * 1.4).clamp(
                                                  0.0,
                                                  1.0,
                                                ),
                                              );
                                          return Opacity(
                                            opacity: opacity,
                                            child: Transform.translate(
                                              offset: Offset(
                                                fromX * (1 - t),
                                                0,
                                              ),
                                              child: inner,
                                            ),
                                          );
                                        },
                                      );
                                    },
                                    child: pane,
                                  ),
                                ),
                              ),
                            ),
                            Container(
                              decoration: BoxDecoration(
                                border: Border(top: BorderSide(color: qy.line)),
                              ),
                              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _DrawerDarkModeRow(
                                    isDark: isDark,
                                    onChanged: (next) => ref
                                        .read(
                                          themeModeControllerProvider.notifier,
                                        )
                                        .setThemeMode(
                                          next
                                              ? ThemeMode.dark
                                              : ThemeMode.light,
                                        ),
                                  ),
                                  InkWell(
                                    borderRadius: AppRadius.innerAll,
                                    onTap: () {
                                      _close();
                                      context.push('/settings');
                                    },
                                    child: SizedBox(
                                      height: 52,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                        ),
                                        child: Row(
                                          children: [
                                            Container(
                                              width: 36,
                                              height: 36,
                                              decoration: BoxDecoration(
                                                color: qy.track,
                                                shape: BoxShape.circle,
                                              ),
                                              alignment: Alignment.center,
                                              child: Icon(
                                                LucideIcons.settings,
                                                size: 18,
                                                color: qy.ink,
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Text(
                                                '设置',
                                                style: TextStyle(
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.w600,
                                                  color: qy.ink,
                                                ),
                                              ),
                                            ),
                                            Icon(
                                              LucideIcons.chevronRight,
                                              size: 18,
                                              color: qy.ink2,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _chatSlivers(
    AsyncValue<List<Conversation>> entries,
    String rawQuery,
    String query,
  ) {
    final qy = context.qy;
    if (rawQuery.isNotEmpty) {
      final activeId = ref.watch(
        activeConversationProvider.select((s) => s.conversationId),
      );
      final effectiveQuery = _debouncedChatQuery.isNotEmpty
          ? _debouncedChatQuery
          : rawQuery;
      final searchAsync = ref.watch(
        conversationSearchProvider(query: effectiveQuery),
      );
      final titleFallbackItems = [
        for (final item in entries.value ?? const <Conversation>[])
          if (item.title.toLowerCase().contains(query))
            ConversationSearchHit(
              conversation: item,
              titleMatched: true,
              matchCount: 0,
              matchedAt: item.updatedAt,
            ),
      ];
      final hits = searchAsync.when(
        data: (results) => results,
        loading: () => titleFallbackItems,
        error: (_, _) => titleFallbackItems,
      );
      if (hits.isEmpty && searchAsync.isLoading) {
        return [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                '正在搜索…',
                style: TextStyle(fontSize: 13, color: qy.ink2),
              ),
            ),
          ),
        ];
      }
      if (hits.isEmpty) {
        return [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                '没有匹配的会话或消息',
                style: TextStyle(fontSize: 13, color: qy.ink2),
              ),
            ),
          ),
        ];
      }
      return [
        _groupHeaderSliver('搜索结果', isFirst: true),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          sliver: SliverList.builder(
            itemCount: hits.length,
            itemBuilder: (context, index) {
              final hit = hits[index];
              final menuTrigger = ConversationMenuTrigger();
              return Padding(
                key: ValueKey('search-${hit.conversation.id}'),
                padding: const EdgeInsets.only(bottom: 2),
                child: ConversationSearchResultTile(
                  hit: hit,
                  query: rawQuery,
                  selected: hit.conversation.id == activeId,
                  onTap: () => _openSearchHit(hit, rawQuery),
                  onLongPress: menuTrigger.toggle,
                  trailingAction: ConversationActionMenu(
                    conversation: hit.conversation,
                    compact: true,
                    trigger: menuTrigger,
                    onClose: _close,
                    onDuplicated: widget.onDuplicatedConversation,
                  ),
                ),
              );
            },
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 12)),
      ];
    }

    return entries.when(
      data: (items) {
        if (items.isEmpty) {
          return [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  '暂无会话',
                  style: TextStyle(fontSize: 13, color: qy.ink2),
                ),
              ),
            ),
          ];
        }

        final collapsedGroups = ref.watch(
          sidebarCollapsedGroupsControllerProvider,
        );
        final groups = groupConversations(items);
        var staggerIndex = 0;
        final animate = _animateIntro;

        final slivers = <Widget>[];
        for (var i = 0; i < groups.length; i++) {
          final group = groups[i];
          final expanded = !collapsedGroups.contains(group.id);
          final headerOrder = staggerIndex++;
          final animateGroup = animate && !_toggledGroups.contains(group.id);
          final baseOrder = staggerIndex;
          if (expanded && animateGroup) {
            staggerIndex += group.items.length;
          }

          slivers.add(
            SliverToBoxAdapter(
              // 隔离分组标题入场动画，避免 SliverToBoxAdapter 向上污染整张 CustomScrollView。
              child: RepaintBoundary(
                child: QiaoyueReveal(
                  key: ValueKey('conversation-group-reveal-${group.id}'),
                  kind: QiaoyueRevealKind.slideItem,
                  animate: animate && headerOrder < AppMotion.listStaggerMax,
                  delay: Duration(milliseconds: 20 + headerOrder * 24),
                  child: ConversationGroupHeader(
                    group: group,
                    expanded: expanded,
                    isFirst: i == 0,
                    onToggle: () => _toggleGroup(group.id),
                  ),
                ),
              ),
            ),
          );
          slivers.add(
            SliverCollapsible(
              key: ValueKey('conversation-group-body-${group.id}'),
              expanded: expanded,
              sliverBuilder: (context) => _conversationListSliver(
                group.items,
                animate: animateGroup,
                baseOrder: baseOrder,
              ),
            ),
          );
        }
        slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 12)));
        return slivers;
      },
      loading: () => [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              '正在读取会话…',
              style: TextStyle(fontSize: 13, color: qy.ink2),
            ),
          ),
        ),
      ],
      error: (error, _) => [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  error is Failure ? error.userMessage : '加载会话列表失败，重试',
                  style: TextStyle(fontSize: 13, color: qy.err),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: () =>
                      ref.invalidate(standaloneConversationsProvider),
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  SliverToBoxAdapter _groupHeaderSliver(
    String label, {
    bool isFirst = false,
    bool animate = false,
    Duration delay = Duration.zero,
  }) {
    final qy = context.qy;
    return SliverToBoxAdapter(
      // 隔离分组标题的入场动画，避免 SliverToBoxAdapter 向上污染整张 CustomScrollView。
      child: RepaintBoundary(
        child: QiaoyueReveal(
          kind: QiaoyueRevealKind.slideItem,
          animate: animate,
          delay: delay,
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, isFirst ? 6 : 12, 18, 4),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                height: 18 / 12,
                fontWeight: FontWeight.w600,
                color: qy.ink2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _conversationListSliver(
    List<Conversation> list, {
    bool animate = false,
    int baseOrder = 0,
    bool showInlineTime = false,
  }) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      sliver: SliverList.builder(
        itemCount: list.length,
        itemBuilder: (context, index) {
          final item = list[index];
          final order = baseOrder + index;
          final shouldAnimate = animate && order < AppMotion.listStaggerMax;
          return QiaoyueReveal(
            key: ValueKey(item.id),
            kind: QiaoyueRevealKind.slideItem,
            animate: shouldAnimate,
            delay: Duration(milliseconds: 30 + order * 24),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: ConversationTile(
                conversation: item,
                compact: true,
                showInlineTime: showInlineTime,
                onOpen: () => _openConversation(item),
                onClose: _close,
                onDuplicated: widget.onDuplicatedConversation,
              ),
            ),
          );
        },
      ),
    );
  }

  List<Widget> _projectSlivers(
    AsyncValue<List<Project>> entries,
    String query,
  ) {
    final qy = context.qy;
    return entries.when(
      data: (items) {
        final filtered = [
          for (final item in items)
            if (item.name.toLowerCase().contains(query)) item,
        ];
        if (filtered.isEmpty) {
          return [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  query.isEmpty ? '暂无项目' : '没有匹配的项目',
                  style: TextStyle(fontSize: 13, color: qy.ink2),
                ),
              ),
            ),
          ];
        }
        final animateProjects = !_projectTabAnimated && query.isEmpty;
        if (animateProjects) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _projectTabAnimated = true;
          });
        }
        return [
          _groupHeaderSliver(query.isEmpty ? '项目' : '搜索结果', isFirst: true),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
            sliver: SliverList.builder(
              itemCount: filtered.length,
              itemBuilder: (context, index) => QiaoyueReveal(
                key: ValueKey('project-reveal-${filtered[index].id}'),
                kind: QiaoyueRevealKind.rise,
                animate: animateProjects && index < AppMotion.listStaggerMax,
                delay: Duration(milliseconds: 20 + index * 28),
                child: _ProjectTile(
                  project: filtered[index],
                  onOpen: () => _openProject(filtered[index].id),
                ),
              ),
            ),
          ),
        ];
      },
      loading: () => [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              '正在读取项目…',
              style: TextStyle(fontSize: 13, color: qy.ink2),
            ),
          ),
        ),
      ],
      error: (error, _) => [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  error is Failure ? error.userMessage : '加载项目列表失败，重试',
                  style: TextStyle(fontSize: 13, color: qy.err),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: () => ref.invalidate(projectsProvider),
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DrawerDarkModeRow extends StatefulWidget {
  const _DrawerDarkModeRow({required this.isDark, required this.onChanged});

  final bool isDark;
  final ValueChanged<bool> onChanged;

  @override
  State<_DrawerDarkModeRow> createState() => _DrawerDarkModeRowState();
}

class _DrawerDarkModeRowState extends State<_DrawerDarkModeRow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _moon = AnimationController(
    vsync: this,
    duration: AppMotion.toggleBounce,
    reverseDuration: AppMotion.toggleBounce,
    value: widget.isDark ? 1 : 0,
  );
  // 双向沿用回弹弹簧；CurvedAnimation 锁定本轮方向，连点开关不跳变。
  late final CurvedAnimation _moonSpring = CurvedAnimation(
    parent: _moon,
    curve: AppMotion.bounceCurve,
    reverseCurve: AppMotion.bounceReverseCurve,
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduce(context);
    if (_reduced) _moon.value = widget.isDark ? 1 : 0;
  }

  @override
  void didUpdateWidget(covariant _DrawerDarkModeRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDark == widget.isDark) return;
    if (_reduced) {
      _moon.value = widget.isDark ? 1 : 0;
    } else if (widget.isDark) {
      _moon.forward();
    } else {
      _moon.reverse();
    }
  }

  @override
  void dispose() {
    _moonSpring.dispose();
    _moon.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return InkWell(
      borderRadius: AppRadius.innerAll,
      onTap: () => widget.onChanged(!widget.isDark),
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: qy.track,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: AnimatedBuilder(
                  animation: _moon,
                  child: Icon(LucideIcons.moon, size: 18, color: qy.ink),
                  builder: (context, child) {
                    final t = _reduced ? _moon.value : _moonSpring.value;
                    final angle = -30 * math.pi / 180 * t;
                    final scale = 1.0 + 0.08 * t;
                    return Transform.rotate(
                      angle: angle,
                      child: Transform.scale(scale: scale, child: child),
                    );
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '深色',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
              ),
              AppElasticSwitch(
                value: widget.isDark,
                onChanged: widget.onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProjectTile extends StatelessWidget {
  const _ProjectTile({required this.project, required this.onOpen});

  final Project project;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final date = project.createdAt;
    return Material(
      key: ValueKey('project-row-${project.id}'),
      color: Colors.transparent,
      borderRadius: AppRadius.innerAll,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: qy.track,
                  borderRadius: AppRadius.innerAll,
                ),
                alignment: Alignment.center,
                child: Icon(LucideIcons.folderKanban, size: 16, color: qy.ink),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    Text(
                      '${date.year}年${date.month}月${date.day}日',
                      style: TextStyle(
                        fontSize: 12,
                        height: 16 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 16, color: qy.ink2),
            ],
          ),
        ),
      ),
    );
  }
}
