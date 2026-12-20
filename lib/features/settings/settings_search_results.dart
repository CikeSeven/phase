import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../browser/browser_clear_data_sheet.dart';
import '../chat/chat_providers.dart';
import '../execution/execution_api.g.dart';
import '../execution/execution_setup_controller.dart';
import '../../../data/models/conversation_mode.dart';
import '../memory/memory_consolidation_records_sheet.dart';
import '../../../data/models/generating_send_mode.dart';
import '../../../data/models/permission_mode.dart';
import '../../../data/repositories/mcp_server_repository.dart';
import '../../../data/repositories/personalization_repository.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../data/repositories/skill_repository.dart';
import '../tools/tool_presentation.dart';
import '../web_search/web_search_controller.dart';
import 'default_conversation_mode_controller.dart';
import 'default_conversation_mode_sheet.dart';
import 'default_permission_mode_controller.dart';
import 'default_permission_mode_sheet.dart';
import 'generating_send_mode_controller.dart';
import 'generating_send_mode_sheet.dart';
import 'generation_speed_display_controller.dart';
import 'input_text_animation_controller.dart';
import 'live_island_controller.dart';
import 'predictive_back_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// 设置搜索态的结果区：跨全部设置项与动态配置项检索，支持同义词与茜色高亮。
///
/// 输入框由设置首页顶栏持有，这里只按 [query] 渲染结果；打开结果前收起键盘，
/// 返回设置页时不会因焦点恢复而重新弹出输入法。
class SettingsSearchResults extends ConsumerWidget {
  const SettingsSearchResults({required this.query, super.key});

  final String query;

  static const _synonymGroups = <List<String>>[
    ['key', 'api key', 'apikey', '密钥', '令牌', '凭证', '凭据', 'token', 'bearer'],
    ['主题', '外观', '浅色', '深色', '暗黑', '跟随系统', 'theme', 'dark', 'light'],
    ['服务商', '模型', 'provider', 'model', 'openai', 'deepseek', 'claude', '千问'],
    [
      '路由',
      '模型路由',
      '摘要',
      '标题',
      '子代理',
      '子任务',
      '委派',
      '轮次',
      'subagent',
      'routing',
      'delegate',
    ],
    ['助手', '提示词', '人设', '对话隐私', '隐私', '会话隔离', 'assistant', 'prompt'],
    ['搜索', '网页搜索', '联网', '引擎', 'tavily', 'duckduckgo', 'bing', 'search'],
    [
      '执行',
      '权限',
      '授权',
      'shizuku',
      '无障碍',
      'root',
      '命令',
      '设备',
      '默认权限',
      '审批',
      '放行',
    ],
    ['规则', '确认', '自动', '工具规则', '策略'],
    ['通知', '提醒', '后台', '任务通知', '灵动岛', '实时动态', '超级岛', '流体云'],
    ['工作区', '环境', 'ubuntu', 'linux', '沙盒', '依赖', '包', 'packages'],
    ['mcp', '远程工具', 'stdio', 'http', '扩展'],
    ['skills', '技能', '文档', '资源'],
    ['记忆', '管理记忆', '长期记忆', '偏好', 'memory', '摘要', '遗忘', '遗忘抑制', '不再记住', '撤销'],
    [
      '个性化',
      '个性化与记忆',
      '关于你',
      '资料',
      '档案',
      '指令',
      '自定义指令',
      '语气',
      '详略',
      '跨会话',
      '历史参考',
      '历史聊天',
      'personalization',
      'profile',
    ],
    ['记忆整理', '自动整理', '自动记忆整理', '后台整理', '整理记录', 'dreaming'],
    ['记忆向量', '向量索引', '向量模型', '语义检索', '混合检索', 'embedding', 'vector'],
    ['项目感知', '项目资料感知', '项目资料', '项目上下文'],
    ['设备环境', '设备环境感知', '环境感知', '时区', 'timezone'],
    ['界面感知', '界面状态感知', '生成式界面', '交互组件'],
    ['图像', '图片', '视频', '生图', '媒体', 'image', 'video'],
    ['动画', '动效', '文字动画', '输入框', '输入', '删除', '穿针', '剪线', 'animation', 'motion'],
    ['速度', '生成速度', '速率', 'tok/s', 'tps', '首字延迟', 'ttft', 'speed', 'token'],
    [
      '返回手势',
      '返回手势预测',
      '预测性返回',
      '侧滑',
      '手势',
      '转场',
      'predictive',
      'back',
      'gesture',
    ],
    ['发送', '生成中发送方式', '排队', '引导', '队列', '插队', '长按', '单击', 'queue', 'steer'],
    ['浏览器', '浏览数据', 'cookie', '缓存', '清理', '登录态', 'cache', 'browser'],
    ['关于', '版本', '许可', '开源'],
  ];

  Future<void> _toggleInputTextAnimation(
    BuildContext context,
    WidgetRef ref,
    bool next,
  ) async {
    try {
      await ref
          .read(inputTextAnimationControllerProvider.notifier)
          .setEnabled(next);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '输入框文字动画设置保存失败',
            ),
          ),
        );
    }
  }

  Future<void> _toggleGenerationSpeedDisplay(
    BuildContext context,
    WidgetRef ref,
    bool next,
  ) async {
    try {
      await ref
          .read(generationSpeedDisplayControllerProvider.notifier)
          .setEnabled(next);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '生成速度显示设置保存失败',
            ),
          ),
        );
    }
  }

  Future<void> _toggleLiveIsland(
    BuildContext context,
    WidgetRef ref,
    bool next, {
    required bool notificationsOk,
    required bool liveUpdatesAllowed,
  }) async {
    try {
      await ref.read(liveIslandControllerProvider.notifier).setEnabled(next);
      if (next && context.mounted) {
        if (!notificationsOk) {
          unawaited(
            ref
                .read(executionSetupControllerProvider.notifier)
                .openPermission(PermissionScreen.notifications),
          );
        } else if (!liveUpdatesAllowed) {
          unawaited(
            ref
                .read(executionSetupControllerProvider.notifier)
                .openPermission(PermissionScreen.liveUpdates),
          );
        }
      }
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(error is Failure ? error.userMessage : '灵动岛设置保存失败'),
          ),
        );
    }
  }

  Future<void> _togglePredictiveBack(
    BuildContext context,
    WidgetRef ref,
    bool next,
  ) async {
    try {
      await ref
          .read(settingsPredictiveBackControllerProvider.notifier)
          .setEnabled(next);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '返回手势预测设置保存失败',
            ),
          ),
        );
    }
  }

  Future<void> _toggleProjectContext(
    BuildContext context,
    WidgetRef ref,
    bool next,
  ) async {
    try {
      final repo = await ref.read(personalizationRepositoryProvider.future);
      await repo.update(
        (current) => current.copyWith(projectContextEnabled: next),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          buildAppSnackBar(
            content: Text(
              error is Failure ? error.userMessage : '项目资料感知设置保存失败',
            ),
          ),
        );
    }
  }

  List<String> _expandTerms(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return const [];
    final terms = <String>{normalized};
    for (final group in _synonymGroups) {
      if (group.any(
        (token) => token.contains(normalized) || normalized.contains(token),
      )) {
        terms.addAll(group);
      }
    }
    return terms.toList();
  }

  List<_SearchEntry> _buildEntries(BuildContext context, WidgetRef ref) {
    final providers = ref.watch(providerProfilesProvider).value ?? const [];
    final assistants = ref.watch(assistantsProvider).value ?? const [];
    final mcpServers = ref.watch(mcpServersProvider).value ?? const [];
    final skills = ref.watch(skillInstallationsProvider).value ?? const [];
    final webSearch = ref.watch(webSearchControllerProvider).value?.settings;
    final personalization = ref.watch(personalizationSettingsProvider).value;
    final projectContextEnabled =
        personalization?.projectContextEnabled ?? true;
    final environmentContextEnabled =
        personalization?.environmentContextEnabled ?? true;
    final uiPerceptionEnabled = personalization?.uiPerceptionEnabled ?? true;
    final defaultPermissionMode = ref.watch(
      defaultPermissionModeControllerProvider,
    );
    final defaultConversationMode = ref.watch(
      defaultConversationModeControllerProvider,
    );
    final inputTextAnimationEnabled = ref.watch(
      inputTextAnimationControllerProvider,
    );
    final generationSpeedDisplayEnabled = ref.watch(
      generationSpeedDisplayControllerProvider,
    );
    final settingsPredictiveBackEnabled = ref.watch(
      settingsPredictiveBackControllerProvider,
    );
    final generatingSendMode = ref.watch(generatingSendModeControllerProvider);
    final liveIslandEnabled = ref.watch(liveIslandControllerProvider);
    final capabilities = ref
        .watch(executionSetupControllerProvider)
        .value
        ?.capabilities
        .value;
    final liveUpdatesSupported = capabilities?.liveUpdatesSupported == true;
    final notificationsOk = capabilities?.notificationsAllowed == true;
    final liveUpdatesAllowed = capabilities?.liveUpdatesAllowed == true;
    final liveIslandReady = notificationsOk && liveUpdatesAllowed;

    final entries = <_SearchEntry>[
      for (final p in providers) ...[
        _SearchEntry(
          icon: QiaoyueIcons.cloud,
          title: 'API Key',
          breadcrumb: '服务商与模型 › ${p.name} › 凭证',
          keywords: [
            p.name,
            p.baseUrl,
            'api key',
            '密钥',
            '多密钥',
            '轮询',
            '令牌',
            '凭证',
            'token',
            '服务商',
          ],
          route: '/settings/providers/${p.id}',
        ),
        _SearchEntry(
          icon: QiaoyueIcons.cloud,
          title: p.name,
          breadcrumb: '服务商与模型 › ${p.models.length} 个模型',
          keywords: [
            p.name,
            p.baseUrl,
            '服务商',
            '模型',
            '代理',
            'proxy',
            'socks',
            '请求头',
            'header',
            '超时',
            '首字超时',
            'timeout',
            '缓存',
            'extra_body',
            'top_p',
            for (final m in p.models) m.id,
            for (final m in p.models) m.label,
          ],
          route: '/settings/providers/${p.id}',
        ),
      ],
      for (final m in mcpServers) ...[
        _SearchEntry(
          icon: QiaoyueIcons.mcp,
          title: 'Bearer 凭据',
          breadcrumb: 'MCP 服务 › ${m.profile.name} › 连接',
          keywords: [
            m.profile.name,
            'bearer',
            '凭据',
            '凭证',
            '密钥',
            '令牌',
            'token',
            'mcp',
          ],
          route: '/settings/extensions/mcp/${m.profile.id}',
        ),
        _SearchEntry(
          icon: QiaoyueIcons.mcp,
          title: m.profile.name,
          breadcrumb: '扩展 › MCP 服务',
          keywords: [m.profile.name, 'mcp', '远程工具'],
          route: '/settings/extensions/mcp/${m.profile.id}',
        ),
      ],
      if (webSearch != null)
        for (final profile in webSearch.profiles)
          _SearchEntry(
            icon: QiaoyueIcons.webSearch,
            title: '搜索服务密钥',
            breadcrumb: '网页搜索 › ${profile.name}',
            keywords: [profile.name, '密钥', '凭证', 'key', '搜索', '网页搜索'],
            route: '/settings/web-search/${profile.id}',
          ),
      for (final assistant in assistants) ...[
        _SearchEntry(
          icon: QiaoyueIcons.assistant,
          title: assistant.name,
          breadcrumb: '模型与助手 › 助手',
          keywords: [
            assistant.name,
            if (assistant.bio.trim().isNotEmpty) assistant.bio.trim(),
            '助手',
            '提示词',
            '人设',
          ],
          route: '/assistants/${assistant.id}',
        ),
        _SearchEntry(
          icon: QiaoyueIcons.memory,
          title: '${assistant.name} · 专属记忆',
          breadcrumb: '助手 › ${assistant.name} › 记忆',
          keywords: [assistant.name, '专属记忆', '助手记忆', '记忆', 'memory'],
          route: '/assistants/${assistant.id}/memories',
        ),
      ],
      for (final skill in skills)
        _SearchEntry(
          icon: QiaoyueIcons.skill,
          title: skill.snapshot.name,
          breadcrumb: '扩展 › Skills',
          keywords: [
            skill.snapshot.name,
            skill.snapshot.description,
            'skills',
            '技能',
          ],
          route: '/settings/extensions/skills/${skill.id}',
        ),
      const _SearchEntry(
        icon: QiaoyueIcons.cloud,
        title: '服务商与模型',
        breadcrumb: '设置 › 模型与助手',
        keywords: ['服务商', '模型', 'api', 'base url', '密钥'],
        route: '/settings/providers',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.route,
        title: '模型路由',
        breadcrumb: '设置 › 模型与助手 · 摘要与标题、子代理、记忆整理、记忆向量',
        keywords: [
          '模型路由',
          '路由',
          '摘要',
          '标题',
          '压缩',
          '子代理',
          '子任务',
          '委派',
          '轮次上限',
          '轮次安全阀',
          '安全阀',
          '记忆整理',
          '自动整理',
          '后台整理',
          '记忆向量',
          '向量索引',
          '向量模型',
          '语义检索',
          'embedding',
          'subagent',
          'routing',
          'delegate',
        ],
        route: '/settings/model-routing',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.memory,
        title: '记忆整理模型',
        breadcrumb: '设置 › 模型与助手 › 模型路由',
        keywords: ['记忆整理', '记忆整理模型', '自动整理', '后台整理', '模型路由', 'dreaming'],
        route: '/settings/model-routing',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.database,
        title: '记忆向量与索引',
        breadcrumb: '设置 › 模型与助手 › 模型路由',
        keywords: [
          '记忆向量',
          '向量索引',
          '向量模型',
          '语义检索',
          '混合检索',
          '维度',
          '重建索引',
          '模型路由',
          'embedding',
          'vector',
        ],
        route: '/settings/model-routing',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.assistant,
        title: '助手',
        breadcrumb: '设置 › 模型与助手',
        keywords: ['助手', '人设', '系统提示词', '对话隐私', '隐私', '会话隔离'],
        route: '/assistants',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.image,
        title: '图像与视频',
        breadcrumb: '设置 › 模型与助手',
        keywords: ['图像', '图片', '视频', '生图', '媒体'],
        route: '/settings/extensions',
      ),
      if (liveUpdatesSupported)
        _SearchEntry(
          icon: QiaoyueIcons.island,
          title: '灵动岛',
          breadcrumb: !liveIslandEnabled
              ? '设置 › 执行与设备 · 已关闭'
              : liveIslandReady
              ? '设置 › 执行与设备 · 实时动态 · 已允许'
              : '设置 › 执行与设备 · 系统未允许实时动态',
          keywords: const [
            '灵动岛',
            '实时动态',
            '超级岛',
            '流体云',
            '通知',
            'live updates',
            'island',
          ],
          trailing: AppElasticSwitch(
            value: liveIslandEnabled,
            onChanged: (next) => unawaited(
              _toggleLiveIsland(
                context,
                ref,
                next,
                notificationsOk: notificationsOk,
                liveUpdatesAllowed: liveUpdatesAllowed,
              ),
            ),
          ),
          onTap: () {
            if (liveIslandEnabled && !liveIslandReady) {
              unawaited(
                ref
                    .read(executionSetupControllerProvider.notifier)
                    .openPermission(
                      notificationsOk
                          ? PermissionScreen.liveUpdates
                          : PermissionScreen.notifications,
                    ),
              );
            } else {
              unawaited(
                _toggleLiveIsland(
                  context,
                  ref,
                  !liveIslandEnabled,
                  notificationsOk: notificationsOk,
                  liveUpdatesAllowed: liveUpdatesAllowed,
                ),
              );
            }
          },
        ),
      const _SearchEntry(
        icon: QiaoyueIcons.execution,
        title: '执行与权限',
        breadcrumb: '设置 › 执行与设备',
        keywords: ['执行', '权限', 'shizuku', '无障碍', 'root', '通知', '任务通知'],
        route: '/settings/execution',
      ),
      _SearchEntry(
        icon: conversationModeIcon(defaultConversationMode),
        title: '默认对话模式',
        breadcrumb: '设置 › 执行与设备 · 当前：${defaultConversationMode.label}',
        keywords: const ['默认对话模式', '对话模式', 'chat', 'agent', '聊天', '代理', '新会话'],
        onTap: () => unawaited(showDefaultConversationModeSheet(context, ref)),
      ),
      _SearchEntry(
        icon: permissionModeIcon(defaultPermissionMode),
        title: '默认权限',
        breadcrumb: '设置 › 执行与设备 · 当前：${defaultPermissionMode.label}',
        keywords: const ['默认权限', '权限模式', '审批', '放行', '新会话'],
        onTap: () => unawaited(showDefaultPermissionModeSheet(context, ref)),
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.toolRules,
        title: '工具规则',
        breadcrumb: '设置 › 执行与设备',
        keywords: ['工具规则', '确认', '自动允许', '拒绝', '策略'],
        route: '/settings/execution/tool-rules',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.terminal,
        title: '环境设置',
        breadcrumb: '设置 › 工作区',
        keywords: [
          '工作区',
          '环境',
          '设备环境',
          '设备环境感知',
          '时区',
          'ubuntu',
          'linux',
          '沙盒',
        ],
        route: '/settings/workspaces',
      ),
      _SearchEntry(
        icon: QiaoyueIcons.localTime,
        title: '设备环境感知',
        breadcrumb:
            '设置 › 工作区 › 环境设置 · 当前：${environmentContextEnabled ? '已开启' : '已关闭'}',
        keywords: const [
          '设备环境',
          '设备环境感知',
          '环境感知',
          '时区',
          '日期',
          '工作区',
          '宿主环境',
          'environment',
          'timezone',
        ],
        route: '/settings/workspaces',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.package,
        title: '依赖包管理',
        breadcrumb: '设置 › 工作区 › 环境设置',
        keywords: ['依赖', '包', '扩展包', 'python', 'node', 'packages'],
        route: '/settings/workspaces/packages',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.mcp,
        title: 'MCP 服务',
        breadcrumb: '设置 › 扩展',
        keywords: ['mcp', '扩展', '工具', '服务器'],
        route: '/settings/extensions/mcp',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.skill,
        title: 'Skills',
        breadcrumb: '设置 › 扩展',
        keywords: ['skills', '技能', '导入'],
        route: '/settings/extensions/skills',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.webSearch,
        title: '网页搜索',
        breadcrumb: '设置 › 扩展',
        keywords: ['网页搜索', '联网', '搜索引擎', '返回来源数'],
        route: '/settings/web-search',
      ),
      _SearchEntry(
        icon: QiaoyueIcons.widget,
        title: '界面状态感知',
        breadcrumb: '设置 › 扩展 · 当前：${uiPerceptionEnabled ? '已开启' : '已关闭'}',
        keywords: const [
          '界面感知',
          '界面状态感知',
          '生成式界面',
          '交互组件',
          '扩展',
          'ui',
          'widget',
        ],
        route: '/settings/extensions',
      ),
      _SearchEntry(
        icon: QiaoyueIcons.project,
        title: '项目资料感知',
        breadcrumb: '项目 · 当前：${projectContextEnabled ? '已开启' : '已关闭'}',
        keywords: const ['项目感知', '项目资料感知', '项目资料', '项目上下文', '项目指令', 'project'],
        trailing: AppElasticSwitch(
          value: projectContextEnabled,
          onChanged: (next) =>
              unawaited(_toggleProjectContext(context, ref, next)),
        ),
        onTap: () => unawaited(
          _toggleProjectContext(context, ref, !projectContextEnabled),
        ),
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.memory,
        title: '个性化与记忆',
        breadcrumb: '设置 › 记忆',
        keywords: [
          '个性化',
          '个性化与记忆',
          '记忆',
          '关于你',
          '个人摘要',
          '用户资料',
          '自定义指令',
          '全局指令',
          '交流风格',
          '语气',
          '详略',
          '历史聊天',
          '历史会话参考',
          '跨会话',
          '动态预算',
          '自动整理',
          '自动记忆整理',
          '后台整理',
          '记忆整理',
          '自动更新',
          '更新前确认',
          '语义检索',
          '记忆向量',
          '向量授权',
          '暂停个性化',
          'dreaming',
          'personalization',
          'profile',
          'memory',
        ],
        route: '/settings/personalization',
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.memory,
        title: '管理记忆',
        breadcrumb: '设置 › 记忆 › 个性化与记忆',
        keywords: [
          '记忆',
          '管理记忆',
          '长期记忆',
          '偏好',
          '全局',
          '摘要',
          '遗忘',
          '遗忘抑制',
          '不再记住',
          '撤销',
          '记忆历史',
          '待确认建议',
          '锁定',
          '导入',
          '导出',
          'memory',
        ],
        route: '/settings/memories',
      ),
      _SearchEntry(
        icon: QiaoyueIcons.logs,
        title: '整理记录',
        breadcrumb: '设置 › 记忆 › 个性化与记忆',
        keywords: const [
          '整理记录',
          '自动整理',
          '自动记忆整理',
          '后台整理',
          '记忆整理',
          '后台活动',
          '失败原因',
          'dreaming',
          '日志',
        ],
        onTap: () => unawaited(showMemoryConsolidationRecordsSheet(context)),
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.appearance,
        title: '外观与主题',
        breadcrumb: '设置 › 通用',
        keywords: ['外观', '主题', '浅色', '深色', '跟随系统'],
        route: '/settings/appearance',
      ),
      _SearchEntry(
        icon: generatingSendModeIcon(generatingSendMode),
        title: '生成中发送方式',
        breadcrumb: '设置 › 通用 · ${generatingSendMode.shortLabel}',
        keywords: const [
          '生成中发送方式',
          '发送方式',
          '发送按钮',
          '排队',
          '引导',
          '队列',
          '插队',
          '长按',
          '单击',
          'queue',
          'steer',
          '通用',
        ],
        onTap: () => unawaited(showGeneratingSendModeSheet(context, ref)),
      ),
      _SearchEntry(
        icon: QiaoyueIcons.inputMotion,
        title: '输入框文字动画',
        breadcrumb: '设置 › 通用 · 当前：${inputTextAnimationEnabled ? '已开启' : '已关闭'}',
        keywords: const [
          '输入框文字动画',
          '文字动画',
          '输入框',
          '输入',
          '删除',
          '动画',
          '动效',
          '穿针',
          '剪线',
          '通用',
        ],
        trailing: AppElasticSwitch(
          value: inputTextAnimationEnabled,
          onChanged: (next) =>
              unawaited(_toggleInputTextAnimation(context, ref, next)),
        ),
        onTap: () => unawaited(
          _toggleInputTextAnimation(context, ref, !inputTextAnimationEnabled),
        ),
      ),
      _SearchEntry(
        icon: QiaoyueIcons.gauge,
        title: '显示生成速度',
        breadcrumb:
            '设置 › 通用 · 当前：${generationSpeedDisplayEnabled ? '已开启' : '已关闭'}',
        keywords: const [
          '显示生成速度',
          '生成速度',
          '速度',
          '速率',
          'tok/s',
          'tps',
          'token',
          '首字延迟',
          'ttft',
          '通用',
        ],
        trailing: AppElasticSwitch(
          value: generationSpeedDisplayEnabled,
          onChanged: (next) =>
              unawaited(_toggleGenerationSpeedDisplay(context, ref, next)),
        ),
        onTap: () => unawaited(
          _toggleGenerationSpeedDisplay(
            context,
            ref,
            !generationSpeedDisplayEnabled,
          ),
        ),
      ),
      _SearchEntry(
        icon: QiaoyueIcons.gesture,
        title: '返回手势预测',
        breadcrumb:
            '设置 › 通用 · ${settingsPredictiveBackEnabled ? '已开启（拖动缩略预览）' : '已关闭（松手水平退出）'}',
        keywords: const [
          '返回手势预测',
          '预测性返回',
          '返回手势',
          '侧滑',
          '手势',
          '转场',
          '设置',
          '助手',
          '动画',
          '动效',
          '通用',
        ],
        trailing: AppElasticSwitch(
          value: settingsPredictiveBackEnabled,
          onChanged: (next) =>
              unawaited(_togglePredictiveBack(context, ref, next)),
        ),
        onTap: () => unawaited(
          _togglePredictiveBack(context, ref, !settingsPredictiveBackEnabled),
        ),
      ),
      _SearchEntry(
        icon: QiaoyueIcons.cookie,
        title: '浏览数据',
        breadcrumb: '设置 › 通用 · Cookie、站点存储与缓存',
        keywords: const ['浏览器', '浏览数据', 'cookie', '缓存', '清理', '登录态', '通用'],
        onTap: () => unawaited(showBrowserClearDataSheet(context, ref)),
      ),
      const _SearchEntry(
        icon: QiaoyueIcons.note,
        title: '关于相月',
        breadcrumb: '设置 › 通用 › 外观',
        keywords: ['关于', '版本', '开源许可'],
        route: '/settings/appearance',
      ),
    ];
    return entries;
  }

  List<_SearchEntry> _filter(List<_SearchEntry> all, String trimmed) {
    if (trimmed.isEmpty) {
      return all.where((e) => e.breadcrumb.startsWith('设置 ›')).take(8).toList();
    }
    final terms = _expandTerms(trimmed);
    final results = <_SearchEntry>[];
    for (final entry in all) {
      final haystack =
          '${entry.title} ${entry.breadcrumb} ${entry.keywords.join(' ')}'
              .toLowerCase();
      if (terms.any(haystack.contains)) {
        results.add(entry);
      }
    }
    return results;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final trimmed = query.trim();
    final matches = _filter(_buildEntries(context, ref), trimmed);

    void open(_SearchEntry item) {
      FocusManager.instance.primaryFocus?.unfocus();
      final onTap = item.onTap;
      if (onTap != null) {
        onTap();
      } else {
        context.push(item.route!);
      }
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            trimmed.isEmpty ? '常用入口' : '找到 ${matches.length} 项',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
        ),
        const SizedBox(height: 8),
        if (matches.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 28),
            decoration: BoxDecoration(
              color: qy.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: qy.line),
            ),
            child: Column(
              children: [
                Text(
                  '未找到「$trimmed」相关设置',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '可尝试搜索「密钥」「主题」「权限」「工作区」等关键词。',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: qy.ink2),
                ),
              ],
            ),
          )
        else
          QiaoyueGroupedCard(
            children: [
              for (final item in matches)
                _SearchResultRow(
                  entry: item,
                  highlight: trimmed,
                  onTap: () => open(item),
                ),
            ],
          ),
      ],
    );
  }
}

class _SearchEntry {
  const _SearchEntry({
    required this.icon,
    required this.title,
    required this.breadcrumb,
    required this.keywords,
    this.route,
    this.trailing,
    this.onTap,
  }) : assert(route != null || onTap != null);

  final QiaoyueIconData icon;
  final String title;
  final String breadcrumb;
  final List<String> keywords;
  final String? route;
  final Widget? trailing;
  final VoidCallback? onTap;
}

class _SearchResultRow extends StatelessWidget {
  const _SearchResultRow({
    required this.entry,
    required this.highlight,
    required this.onTap,
  });

  final _SearchEntry entry;
  final String highlight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: qy.user,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: QiaoyueIcon(entry.icon, size: 18, color: qy.ink),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _HighlightedText(
                      text: entry.title,
                      query: highlight,
                      style: TextStyle(
                        fontSize: 15,
                        height: 22 / 15,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    const SizedBox(height: 1),
                    _HighlightedText(
                      text: entry.breadcrumb,
                      query: highlight,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: qy.ink2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              entry.trailing ??
                  QiaoyueIcon(
                    QiaoyueIcons.chevronRight,
                    size: 18,
                    color: qy.ink2,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HighlightedText extends StatelessWidget {
  const _HighlightedText({
    required this.text,
    required this.query,
    required this.style,
  });

  final String text;
  final String query;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    if (query.isEmpty) return Text(text, style: style);
    final qy = context.qy;
    final lowerText = text.toLowerCase();
    final lowerQuery = query.toLowerCase();
    final index = lowerText.indexOf(lowerQuery);
    if (index < 0) return Text(text, style: style);

    return Text.rich(
      TextSpan(
        style: style,
        children: [
          if (index > 0) TextSpan(text: text.substring(0, index)),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                color: qy.halo,
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                text.substring(index, index + query.length),
                style: style.copyWith(
                  color: qy.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          if (index + query.length < text.length)
            TextSpan(text: text.substring(index + query.length)),
        ],
      ),
    );
  }
}
