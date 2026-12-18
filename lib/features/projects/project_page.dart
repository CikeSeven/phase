import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_elastic_switch.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/app_snack_bar.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/conversation.dart';
import '../../data/models/conversation_search_result.dart';
import '../../data/models/project.dart';
import '../../data/models/ssh_profile.dart';
import '../../data/repositories/personalization_repository.dart';
import '../../data/repositories/project_repository.dart';
import '../../data/repositories/ssh_profile_repository.dart';
import '../../data/repositories/workspace_repository.dart';
import '../chat/chat_controller.dart';
import '../chat/conversation_action_menu.dart';
import '../chat/conversation_search_result_tile.dart';
import '../chat/conversation_tile.dart';
import '../workspace/workspace_actions.dart';
import 'project_navigation.dart';
import 'project_providers.dart';
import '../../core/widgets/icons/icons.dart';

class ProjectPage extends ConsumerStatefulWidget {
  const ProjectPage({required this.id, super.key});

  final String id;

  @override
  ConsumerState<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends ConsumerState<ProjectPage> {
  final _search = TextEditingController();
  Timer? _searchDebounce;
  String _debouncedQuery = '';
  bool _opening = false;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    final trimmed = value.trim();
    _searchDebounce?.cancel();
    if (trimmed.isEmpty) {
      setState(() => _debouncedQuery = '');
      return;
    }
    setState(() {});
    _searchDebounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      if (_debouncedQuery != trimmed) {
        setState(() => _debouncedQuery = trimmed);
      }
    });
  }

  Future<void> _openChat([
    String? conversationId,
    String? messageId,
    String? query,
  ]) async {
    if (_opening) return;
    FocusScope.of(context).unfocus();
    setState(() => _opening = true);
    try {
      await openProjectConversation(
        context,
        ref,
        widget.id,
        conversationId: conversationId,
        messageId: messageId,
        query: query,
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
                icon: const QiaoyueIcon(QiaoyueIcons.newChat, size: 20),
              ),
            ],
      body: project.when(
        loading: () => const Center(child: AppLoadingIndicator()),
        error: (error, _) => AppEmptyState(
          icon: QiaoyueIcons.folder,
          title: '无法读取项目',
          message: error is Failure ? error.userMessage : '读取项目失败',
          action: OutlinedButton(
            onPressed: () => ref.invalidate(projectProvider(widget.id)),
            child: const Text('重试'),
          ),
        ),
        data: (value) => value == null
            ? const AppEmptyState(
                icon: QiaoyueIcons.folder,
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
                                child: QiaoyueIcon(
                                  QiaoyueIcons.project,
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
                      icon: QiaoyueIcons.workspace,
                      title: '项目文件',
                      subtitle: '项目根目录 · 浏览工作区文件与资料',
                      onTap: () => context.push(
                        '/settings/workspaces/${project.workspaceId}',
                      ),
                    ),
                    _ProjectInstructionsRow(project: project),
                    const _ProjectContextPerceptionRow(),
                    _ProjectSshBindingRow(workspaceId: project.workspaceId),
                  ],
                ),
                const SizedBox(height: AppSpacing.section),
                QiaoyueSectionHeader(
                  title: '会话',
                  trailing: FilledButton.icon(
                    key: const ValueKey('new-project-conversation'),
                    style: AppControlStyle.inkPrimary(context, compact: true),
                    onPressed: _opening ? null : () => _openChat(),
                    icon: const QiaoyueIcon(QiaoyueIcons.newChat, size: 15),
                    label: const Text('新会话'),
                  ),
                ),
                const SizedBox(height: AppSpacing.s),
                QiaoyueSearchBar(
                  key: const ValueKey('project-conversation-search'),
                  controller: _search,
                  hintText: '搜索标题或消息内容',
                  onChanged: _onSearchChanged,
                  onClear: () => _onSearchChanged(''),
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
            icon: QiaoyueIcons.error,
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
        final rawQuery = _search.text.trim();
        final query = rawQuery.toLowerCase();
        if (rawQuery.isNotEmpty) {
          final effectiveQuery = _debouncedQuery.isNotEmpty
              ? _debouncedQuery
              : rawQuery;
          final searchAsync = ref.watch(
            conversationSearchProvider(
              query: effectiveQuery,
              projectId: widget.id,
            ),
          );
          final titleFallback = [
            for (final item in items)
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
            loading: () => titleFallback,
            error: (_, _) => titleFallback,
          );
          if (hits.isEmpty) {
            return SliverToBoxAdapter(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: Text(
                    searchAsync.isLoading ? '正在搜索…' : '没有匹配的会话或消息',
                    style: TextStyle(fontSize: 14, color: qy.ink2),
                  ),
                ),
              ),
            );
          }
          return SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
            sliver: SliverList.builder(
              itemCount: hits.length,
              itemBuilder: (context, index) {
                final hit = hits[index];
                final menuTrigger = ConversationMenuTrigger();
                return Padding(
                  key: ValueKey('project-search-${hit.conversation.id}'),
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: ConversationSearchResultTile(
                    hit: hit,
                    query: rawQuery,
                    selected: false,
                    showProjectBadge: false,
                    onTap: () => _openChat(
                      hit.conversation.id,
                      hit.matchedMessageId,
                      rawQuery,
                    ),
                    onLongPress: menuTrigger.toggle,
                    trailingAction: ConversationActionMenu(
                      conversation: hit.conversation,
                      compact: true,
                      trigger: menuTrigger,
                    ),
                  ),
                );
              },
            ),
          );
        }

        if (items.isEmpty) {
          return SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.page,
                vertical: AppSpacing.s,
              ),
              child: Container(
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
                    const QiaoyueThreadEmptyArtwork(width: 140, height: 88),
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
                      icon: const QiaoyueIcon(QiaoyueIcons.newChat, size: 16),
                      label: const Text('发起新会话'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        final indices = {
          for (var index = 0; index < items.length; index++)
            ValueKey(items[index].id): index,
        };
        return SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final item = items[index];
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
              childCount: items.length,
              findChildIndexCallback: (key) => indices[key],
            ),
          ),
        );
      },
    );
  }
}

class _ProjectSshBindingRow extends ConsumerWidget {
  const _ProjectSshBindingRow({required this.workspaceId});

  final String workspaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final workspace = ref.watch(workspaceProvider(workspaceId)).value;
    final profiles = ref.watch(sshProfilesStreamProvider).value ?? const [];
    final boundId = workspace?.sshProfileId;
    SshProfile? bound;
    if (boundId != null) {
      for (final item in profiles) {
        if (item.id == boundId) {
          bound = item;
          break;
        }
      }
    }

    return QiaoyueSettingsRow(
      key: const ValueKey('project-ssh-binding'),
      icon: bound == null ? QiaoyueIcons.storage : QiaoyueIcons.server,
      title: '工作区环境',
      subtitle: bound == null
          ? '本机 Ubuntu 工作区'
          : 'SSH · ${bound.name}（${bound.endpointLabel}）',
      trailing: bound == null
          ? null
          : const QiaoyueStatusPill(label: 'SSH', tone: QiaoyuePillTone.ready),
      onTap: () => _openPicker(context, ref, boundId, profiles),
    );
  }

  Future<void> _openPicker(
    BuildContext context,
    WidgetRef ref,
    String? currentId,
    List<SshProfile> profiles,
  ) async {
    final qy = context.qy;
    await showAppOptionSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return AppSheet(
          title: '选择项目工作区环境',
          fitContent: true,
          scrollableChild: false,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                QiaoyueGroupedCard(
                  children: [
                    QiaoyueSettingsRow(
                      icon: QiaoyueIcons.storage,
                      title: '本机 Ubuntu 工作区',
                      subtitle: '使用手机本地托管目录与 Ubuntu 运行环境',
                      showChevron: false,
                      trailing: currentId == null
                          ? QiaoyueIcon(
                              QiaoyueIcons.confirm,
                              size: 18,
                              color: qy.accent,
                            )
                          : null,
                      onTap: () async {
                        Navigator.pop(sheetContext);
                        await _bind(context, ref, null);
                      },
                    ),
                    for (final profile in profiles)
                      QiaoyueSettingsRow(
                        icon: QiaoyueIcons.server,
                        title: profile.name,
                        subtitle:
                            '${profile.endpointLabel} · ${profile.normalizedRemoteRoot}',
                        showChevron: false,
                        trailing: currentId == profile.id
                            ? QiaoyueIcon(
                                QiaoyueIcons.confirm,
                                size: 18,
                                color: qy.accent,
                              )
                            : null,
                        onTap: () async {
                          Navigator.pop(sheetContext);
                          await _bind(context, ref, profile.id);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  style: AppControlStyle.secondaryOutlined(sheetContext),
                  onPressed: () {
                    Navigator.pop(sheetContext);
                    context.push('/settings/workspaces/ssh');
                  },
                  icon: const QiaoyueIcon(QiaoyueIcons.add, size: 16),
                  label: const Text('管理 SSH 远程主机'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _bind(
    BuildContext context,
    WidgetRef ref,
    String? sshProfileId,
  ) async {
    try {
      final repo = await ref.read(workspaceRepositoryProvider.future);
      await repo.bindSshProfile(workspaceId, sshProfileId);
      ref.invalidate(workspaceProvider(workspaceId));
      ref.invalidate(workspaceEntriesProvider);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(sshProfileId == null ? '已切换回本机工作区' : '已绑定 SSH 远程工作区'),
        ),
      );
    } on Failure catch (failure) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: Text(failure.userMessage)));
    }
  }
}

class _ProjectInstructionsRow extends ConsumerWidget {
  const _ProjectInstructionsRow({required this.project});

  final Project project;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasInstructions = project.instructions.trim().isNotEmpty;
    final hasDescription = project.description.trim().isNotEmpty;
    final subtitle = hasInstructions
        ? project.instructions.trim()
        : (hasDescription
              ? project.description.trim()
              : '设置项目背景与专属指令，仅本项目会话生效');
    return QiaoyueSettingsRow(
      key: const ValueKey('project-instructions'),
      icon: QiaoyueIcons.prompt,
      title: '项目说明与指令',
      subtitle: subtitle,
      trailing: hasInstructions
          ? const QiaoyueStatusPill(
              label: '已配置',
              tone: QiaoyuePillTone.ready,
              showDot: false,
            )
          : null,
      onTap: () => _openEditor(context, ref),
    );
  }

  Future<void> _openEditor(BuildContext context, WidgetRef ref) async {
    final descController = TextEditingController(text: project.description);
    final instController = TextEditingController(text: project.instructions);
    try {
      final saved = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) => AppDialog(
          title: '项目说明与指令',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const QiaoyueFieldLabel('项目说明'),
              TextField(
                key: const ValueKey('project-description-field'),
                controller: descController,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(hintText: '一句话概括项目目标与技术栈'),
              ),
              const SizedBox(height: 12),
              const QiaoyueFieldLabel('项目指令'),
              TextField(
                key: const ValueKey('project-instructions-field'),
                controller: instController,
                minLines: 3,
                maxLines: 8,
                decoration: const InputDecoration(
                  hintText: '本项目会话共同遵循的规范、约定或上下文约束',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('save-project-instructions'),
              style: AppControlStyle.inkPrimary(dialogContext, compact: true),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (saved != true || !context.mounted) return;
      final repo = await ref.read(projectRepositoryProvider.future);
      await repo.updateDetails(
        project.id,
        description: descController.text.trim(),
        instructions: instController.text.trim(),
      );
      ref.invalidate(projectProvider(project.id));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('已保存项目说明与指令')));
    } on Failure catch (failure) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: Text(failure.userMessage)));
    } finally {
      descController.dispose();
      instController.dispose();
    }
  }
}

/// 项目资料感知全局开关（独立于「暂停个性化」，控制项目说明、指令与资料索引注入）。
class _ProjectContextPerceptionRow extends ConsumerStatefulWidget {
  const _ProjectContextPerceptionRow();

  @override
  ConsumerState<_ProjectContextPerceptionRow> createState() =>
      _ProjectContextPerceptionRowState();
}

class _ProjectContextPerceptionRowState
    extends ConsumerState<_ProjectContextPerceptionRow> {
  bool _saving = false;

  Future<void> _toggle(bool next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      await repo.update(
        (current) => current.copyWith(projectContextEnabled: next),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '项目资料感知设置保存失败',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final personalization = ref.watch(personalizationSettingsProvider).value;
    final enabled = personalization?.projectContextEnabled ?? true;
    return QiaoyueSettingsRow(
      key: const ValueKey('project-context-perception'),
      icon: QiaoyueIcons.project,
      title: '项目资料感知',
      subtitle: enabled ? '已开启 · 对所有项目会话生效' : '已关闭 · 对所有项目会话生效',
      showChevron: false,
      trailing: AppElasticSwitch(
        key: const ValueKey('project-context-perception-switch'),
        value: enabled,
        onChanged: _saving ? null : (next) => unawaited(_toggle(next)),
      ),
      onTap: _saving ? null : () => unawaited(_toggle(!enabled)),
    );
  }
}
