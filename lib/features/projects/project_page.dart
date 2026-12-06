import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/conversation.dart';
import '../../data/models/project.dart';
import '../chat/conversation_tile.dart';
import '../workspace/workspace_actions.dart';
import 'project_navigation.dart';
import 'project_providers.dart';

class ProjectPage extends ConsumerStatefulWidget {
  const ProjectPage({required this.id, super.key});

  final String id;

  @override
  ConsumerState<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends ConsumerState<ProjectPage> {
  final _search = TextEditingController();
  bool _opening = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _openChat([String? conversationId]) async {
    if (_opening) return;
    FocusScope.of(context).unfocus();
    setState(() => _opening = true);
    try {
      await openProjectConversation(
        context,
        ref,
        widget.id,
        conversationId: conversationId,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '打开会话失败'),
        ),
      );
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(projectProvider(widget.id));
    final projectValue = project.value;

    return AppScaffold(
      title: projectValue?.name ?? '项目',
      subtitle: projectValue == null
          ? null
          : '创建于 ${projectValue.createdAt.year} 年 ${projectValue.createdAt.month} 月 ${projectValue.createdAt.day} 日',
      actions: projectValue == null
          ? const []
          : [
              IconButton(
                tooltip: '新会话',
                onPressed: _opening ? null : () => _openChat(),
                icon: const Icon(LucideIcons.plus, size: 20),
              ),
            ],
      body: project.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => AppEmptyState(
          icon: LucideIcons.folder,
          title: '无法读取项目',
          message: error is Failure ? error.userMessage : '读取项目失败',
          action: OutlinedButton(
            onPressed: () => ref.invalidate(projectProvider(widget.id)),
            child: const Text('重试'),
          ),
        ),
        data: (value) => value == null
            ? const AppEmptyState(
                icon: LucideIcons.folder,
                title: '项目已不存在',
                message: '返回项目列表查看其余项目。',
              )
            : _content(value),
      ),
    );
  }

  Widget _content(Project project) {
    final conversations = ref.watch(projectConversationsProvider(project.id));
    final rootEntries = ref.watch(
      workspaceEntriesProvider(project.workspaceId, '.'),
    );
    final attachments = ref.watch(projectAttachmentsProvider(project.id));
    final qy = context.qy;
    final date = project.createdAt;

    return CustomScrollView(
      key: PageStorageKey('project-${project.id}'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.page,
            AppSpacing.m,
            AppSpacing.page,
            AppSpacing.m,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QiaoyueGroupedCard(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: qy.user,
                                  borderRadius: AppRadius.innerAll,
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  LucideIcons.folderKanban,
                                  size: 20,
                                  color: qy.ink,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      project.name,
                                      style: QiaoyueTypography.serif(
                                        fontSize: 17,
                                        height: 24,
                                        fontWeight: FontWeight.w600,
                                        color: qy.ink,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '创建于 ${date.year} 年 ${date.month} 月 ${date.day} 日',
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 17 / 12,
                                        color: qy.ink2,
                                        fontFeatures:
                                            QiaoyueTypography.tabularFeatures,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              QiaoyueStatusPill(
                                label:
                                    '${conversations.value?.length ?? 0} 个会话',
                                tone: QiaoyuePillTone.neutral,
                                showDot: false,
                              ),
                              QiaoyueStatusPill(
                                label: '${rootEntries.value?.length ?? 0} 个文件项',
                                tone: QiaoyuePillTone.neutral,
                                showDot: false,
                              ),
                              QiaoyueStatusPill(
                                label: '${attachments.value?.length ?? 0} 份资料',
                                tone: QiaoyuePillTone.neutral,
                                showDot: false,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    QiaoyueSettingsRow(
                      key: const ValueKey('project-files'),
                      icon: LucideIcons.folderOpen,
                      title: '项目文件',
                      subtitle: '项目根目录 · 浏览工作区文件与资料',
                      onTap: () => context.push(
                        '/settings/workspaces/${project.workspaceId}',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.section),
                QiaoyueSectionHeader(
                  title: '会话',
                  trailing: FilledButton.icon(
                    key: const ValueKey('new-project-conversation'),
                    style: AppControlStyle.inkPrimary(context, compact: true),
                    onPressed: _opening ? null : () => _openChat(),
                    icon: const Icon(LucideIcons.plus, size: 15),
                    label: const Text('新会话'),
                  ),
                ),
                const SizedBox(height: AppSpacing.s),
                QiaoyueSearchBar(
                  key: const ValueKey('project-conversation-search'),
                  controller: _search,
                  hintText: '搜索会话',
                  onChanged: (_) => setState(() {}),
                  onClear: () => setState(() {}),
                ),
              ],
            ),
          ),
        ),
        _conversationList(conversations),
        SliverToBoxAdapter(
          child: SizedBox(
            height: AppSpacing.l + MediaQuery.paddingOf(context).bottom,
          ),
        ),
      ],
    );
  }

  Widget _conversationList(AsyncValue<List<Conversation>> conversations) {
    final qy = context.qy;
    return conversations.when(
      loading: () => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.page),
          child: Text(
            '正在读取会话…',
            style: TextStyle(fontSize: 13, color: qy.ink2),
          ),
        ),
      ),
      error: (error, _) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
          child: QiaoyueStatusBanner(
            icon: LucideIcons.circleAlert,
            title: '读取会话失败',
            message: error is Failure ? error.userMessage : '可稍后重试',
            tone: QiaoyuePillTone.warning,
            action: OutlinedButton(
              onPressed: () =>
                  ref.invalidate(projectConversationsProvider(widget.id)),
              child: const Text('重试'),
            ),
          ),
        ),
      ),
      data: (items) {
        final query = _search.text.trim().toLowerCase();
        final filtered = [
          for (final item in items)
            if (item.title.toLowerCase().contains(query)) item,
        ];
        if (filtered.isEmpty) {
          return SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.page,
                vertical: AppSpacing.s,
              ),
              child: query.isEmpty
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 28,
                      ),
                      decoration: BoxDecoration(
                        color: qy.surface,
                        borderRadius: AppRadius.panelAll,
                        border: Border.all(color: qy.line),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const QiaoyueThreadEmptyArtwork(
                            width: 140,
                            height: 88,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '暂无会话',
                            style: QiaoyueTypography.serif(
                              fontSize: 17,
                              height: 24,
                              fontWeight: FontWeight.w600,
                              color: qy.ink,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '在此项目中发起新会话，与模型探讨项目代码或资料。',
                            style: TextStyle(
                              fontSize: 13,
                              height: 20 / 13,
                              color: qy.ink2,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            style: AppControlStyle.inkPrimary(context),
                            onPressed: _opening ? null : () => _openChat(),
                            icon: const Icon(LucideIcons.plus, size: 16),
                            label: const Text('发起新会话'),
                          ),
                        ],
                      ),
                    )
                  : Center(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.xl),
                        child: Text(
                          '没有匹配的会话',
                          style: TextStyle(fontSize: 14, color: qy.ink2),
                        ),
                      ),
                    ),
            ),
          );
        }
        final indices = {
          for (var index = 0; index < filtered.length; index++)
            ValueKey(filtered[index].id): index,
        };
        return SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final item = filtered[index];
                return Padding(
                  key: ValueKey(item.id),
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: ConversationTile(
                    conversation: item,
                    onOpen: () => _openChat(item.id),
                    onDuplicated: (id) => _openChat(id),
                  ),
                );
              },
              childCount: filtered.length,
              findChildIndexCallback: (key) => indices[key],
            ),
          ),
        );
      },
    );
  }
}
