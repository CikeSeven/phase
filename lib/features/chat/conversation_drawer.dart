import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/conversation.dart';
import '../../../data/models/project.dart';
import '../projects/create_project_dialog.dart';
import '../projects/project_providers.dart';
import '../settings/theme_mode_controller.dart';
import 'chat_controller.dart';
import 'conversation_tile.dart';
import 'sidebar_mode.dart';

/// 巧月会话侧栏：316dp 宽、`surface` 底色、右侧圆角 20、分段切换「聊天 / 项目」、
/// 墨色「新会话」、分组列表（置顶 / 今天 / 更早）、底部深色开关与设置入口。
class ConversationDrawer extends ConsumerStatefulWidget {
  const ConversationDrawer({
    required this.width,
    this.open = true,
    this.onNewConversation,
    this.onOpenConversation,
    this.onOpenProject,
    this.onDuplicatedConversation,
    super.key,
  });

  final double width;
  final bool open;
  final VoidCallback? onNewConversation;
  final ValueChanged<Conversation>? onOpenConversation;
  final ValueChanged<String>? onOpenProject;
  final ValueChanged<String>? onDuplicatedConversation;

  @override
  ConsumerState<ConversationDrawer> createState() => _ConversationDrawerState();
}

class _ConversationDrawerState extends ConsumerState<ConversationDrawer> {
  final _chatSearch = TextEditingController();
  final _projectSearch = TextEditingController();
  final _chatScroll = ScrollController();
  final _projectScroll = ScrollController();

  @override
  void dispose() {
    _chatSearch.dispose();
    _projectSearch.dispose();
    _chatScroll.dispose();
    _projectScroll.dispose();
    super.dispose();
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
    _close();
    final open = widget.onOpenConversation;
    if (open != null) {
      open(conversation);
      return;
    }
    try {
      await ref
          .read(chatControllerProvider.notifier)
          .openConversation(conversation.id);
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
    final query = search.text.trim().toLowerCase();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const radius = BorderRadius.horizontal(
      right: Radius.circular(AppRadius.sheet),
    );

    final slivers = isChat
        ? _chatSlivers(ref.watch(standaloneConversationsProvider), query)
        : _projectSlivers(ref.watch(projectsProvider), query);

    return Drawer(
      width: widget.width,
      elevation: 0,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: radius),
      child: Material(
        color: qy.surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: CustomScrollView(
                  key: ValueKey(
                    isChat
                        ? 'conversation-drawer-scroll'
                        : 'project-drawer-scroll',
                  ),
                  controller: isChat ? _chatScroll : _projectScroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                                  (value: SidebarMode.projects, label: '项目'),
                                ],
                                onChanged: (next) => ref
                                    .read(
                                      sidebarModeControllerProvider.notifier,
                                    )
                                    .select(next),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: FilledButton.icon(
                                style: AppControlStyle.inkPrimary(
                                  context,
                                  compact: true,
                                ),
                                onPressed: isChat
                                    ? () {
                                        ref
                                            .read(
                                              chatControllerProvider.notifier,
                                            )
                                            .startNewConversation();
                                        _close();
                                        widget.onNewConversation?.call();
                                      }
                                    : _createProject,
                                icon: const Icon(LucideIcons.plus, size: 17),
                                label: Text(isChat ? '新会话' : '新建项目'),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: QiaoyueSearchBar(
                                key: ValueKey(
                                  isChat
                                      ? 'conversation-search'
                                      : 'project-search',
                                ),
                                controller: search,
                                hintText: isChat ? '搜索会话' : '搜索项目',
                                onChanged: (_) => setState(() {}),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    ...slivers,
                  ],
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: qy.line)),
                ),
                padding: const EdgeInsets.fromLTRB(16, 6, 12, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          isDark ? LucideIcons.moon : LucideIcons.sun,
                          size: 16,
                          color: qy.ink2,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '深色',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: qy.ink,
                            ),
                          ),
                        ),
                        AppElasticSwitch(
                          value: isDark,
                          onChanged: (next) => ref
                              .read(themeModeControllerProvider.notifier)
                              .setThemeMode(
                                next ? ThemeMode.dark : ThemeMode.light,
                              ),
                        ),
                      ],
                    ),
                    InkWell(
                      borderRadius: AppRadius.innerAll,
                      onTap: () {
                        _close();
                        context.push('/settings');
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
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
                  ],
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
    String query,
  ) {
    final qy = context.qy;
    return entries.when(
      data: (items) {
        final filtered = [
          for (final item in items)
            if (item.title.toLowerCase().contains(query)) item,
        ];
        if (filtered.isEmpty) {
          return [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  query.isEmpty ? '暂无会话' : '没有匹配的会话',
                  style: TextStyle(fontSize: 13, color: qy.ink2),
                ),
              ),
            ),
          ];
        }

        if (query.isNotEmpty) {
          return [
            _groupHeaderSliver('搜索结果'),
            _conversationListSliver(filtered),
          ];
        }

        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day);
        final pinned = <Conversation>[];
        final today = <Conversation>[];
        final earlier = <Conversation>[];
        for (final item in filtered) {
          if (item.pinned) {
            pinned.add(item);
          } else if (!item.updatedAt.isBefore(todayStart)) {
            today.add(item);
          } else {
            earlier.add(item);
          }
        }

        return [
          if (pinned.isNotEmpty) ...[
            _groupHeaderSliver('置顶'),
            _conversationListSliver(pinned),
          ],
          if (today.isNotEmpty) ...[
            _groupHeaderSliver('今天'),
            _conversationListSliver(today),
          ],
          if (earlier.isNotEmpty) ...[
            _groupHeaderSliver('更早'),
            _conversationListSliver(earlier),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ];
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

  Widget _groupHeaderSliver(String label) {
    final qy = context.qy;
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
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
    );
  }

  Widget _conversationListSliver(List<Conversation> list) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      sliver: SliverList.builder(
        itemCount: list.length,
        itemBuilder: (context, index) {
          final item = list[index];
          return Padding(
            key: ValueKey(item.id),
            padding: const EdgeInsets.only(bottom: 2),
            child: ConversationTile(
              conversation: item,
              onOpen: () => _openConversation(item),
              onClose: _close,
              onDuplicated: widget.onDuplicatedConversation,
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
        return [
          _groupHeaderSliver(query.isEmpty ? '项目' : '搜索结果'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
            sliver: SliverList.builder(
              itemCount: filtered.length,
              itemBuilder: (context, index) => _ProjectTile(
                project: filtered[index],
                onOpen: () => _openProject(filtered[index].id),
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
