import '../../features/memory/memories_page.dart';
import '../../features/workspace/ssh/ssh_profile_edit_page.dart';
import '../../features/workspace/ssh/ssh_profiles_page.dart';
import '../../features/workspace/terminal/terminal_page.dart';
import '../../features/workspace/workspace_packages_page.dart';
import '../../features/workspace/workspaces_page.dart';
import '../../features/workspace/workspace_files_page.dart';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../data/models/memory_entry.dart';
import '../../features/assistants/assistant_create_page.dart';
import '../../features/assistants/assistant_detail_page.dart';
import '../../features/assistants/assistant_memories_page.dart';
import '../../features/assistants/assistants_page.dart';
import '../../features/chat/chat_page.dart';
import '../../features/projects/project_page.dart';
import '../../features/projects/project_chat_page.dart';
import '../../features/projects/project_navigation.dart';
import '../../features/chat/html_preview_page.dart';
import '../../features/providers_config/provider_edit_page.dart';
import '../../features/providers_config/providers_page.dart';
import '../../features/settings/model_routing_page.dart';
import '../../features/settings/personalization_page.dart';
import '../../features/settings/settings_appearance_page.dart';
import '../../features/settings/settings_page.dart';
import '../../features/tools/run_recovery_page.dart';
import '../../features/tools/tool_records_page.dart';
import '../../features/execution/execution_settings_page.dart';
import '../../features/tools/tool_permission_rules_page.dart';
import '../../features/mcp/mcp_servers_page.dart';
import '../../features/mcp/mcp_edit_page.dart';
import '../../features/settings/extensions_page.dart';
import '../../features/skills/skills_page.dart';
import '../../features/skills/skill_import_page.dart';
import '../../features/skills/skill_detail_page.dart';
import '../../features/skills/skill_resource_page.dart';
import '../../features/web_search/web_search_page.dart';
import '../../features/web_search/web_search_profile_page.dart';
import 'settings_material_page.dart';

part 'app_router.g.dart';

/// 应用路由表。页面转场与预测性返回统一由主题提供，设置页保持底层页面静止。
///
/// 每条路由必须显式给出 pageBuilder：go_router 18 靠检测 material_ui 包的
/// MaterialApp 决定页面类型，而本应用用的是 Flutter SDK 内置的 MaterialApp，
/// 检测失败会让所有路由退化为无动画的 NoTransitionPage（且失去预测性返回）。
@Riverpod(keepAlive: true)
GoRouter appRouter(Ref ref) {
  MaterialPage<void> materialPage(GoRouterState state, Widget child) {
    final path = state.matchedLocation;
    // 助手保留独立的深链路径，但列表和编辑页与设置共用可切换的预测性返回转场。
    final settingsSection =
        path == '/settings' ||
        path.startsWith('/settings/') ||
        path == '/assistants' ||
        path.startsWith('/assistants/');
    return settingsSection
        ? SettingsMaterialPage(key: state.pageKey, child: child)
        : MaterialPage(key: state.pageKey, child: child);
  }

  return GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/tasks',
        pageBuilder: (context, state) =>
            materialPage(state, const RunRecoveryPage()),
      ),
      GoRoute(
        path: '/conversations/:id/tools',
        pageBuilder: (context, state) => materialPage(
          state,
          ToolRecordsPage(conversationId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: '/',
        pageBuilder: (context, state) => materialPage(state, const ChatPage()),
      ),
      GoRoute(
        path: '/projects/:projectId',
        pageBuilder: (context, state) => materialPage(
          state,
          ProjectPage(id: state.pathParameters['projectId']!),
        ),
        routes: [
          GoRoute(
            path: 'conversations/:conversationId',
            pageBuilder: (context, state) => materialPage(
              state,
              ProjectChatPage(
                projectId: state.pathParameters['projectId']!,
                conversationId: state.pathParameters['conversationId'] == 'new'
                    ? null
                    : state.pathParameters['conversationId'],
                navigation: state.extra is ProjectChatNavigation
                    ? state.extra as ProjectChatNavigation
                    : null,
              ),
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/html-preview',
        pageBuilder: (context, state) => materialPage(
          state,
          HtmlPreviewPage(
            code: state.extra is String ? state.extra as String : null,
          ),
        ),
      ),
      GoRoute(
        path: '/settings',
        pageBuilder: (context, state) =>
            materialPage(state, const SettingsPage()),
        routes: [
          GoRoute(
            path: 'appearance',
            pageBuilder: (context, state) =>
                materialPage(state, const SettingsAppearancePage()),
          ),
          GoRoute(
            path: 'model-routing',
            pageBuilder: (context, state) =>
                materialPage(state, const ModelRoutingPage()),
          ),
          GoRoute(
            path: 'web-search',
            pageBuilder: (context, state) =>
                materialPage(state, const WebSearchPage()),
            routes: [
              GoRoute(
                path: 'new',
                pageBuilder: (context, state) =>
                    materialPage(state, const WebSearchProfilePage()),
              ),
              GoRoute(
                path: ':id',
                pageBuilder: (context, state) => materialPage(
                  state,
                  WebSearchProfilePage(profileId: state.pathParameters['id']),
                ),
              ),
            ],
          ),
          GoRoute(
            path: 'personalization',
            pageBuilder: (context, state) =>
                materialPage(state, const PersonalizationPage()),
          ),
          GoRoute(
            path: 'memories',
            pageBuilder: (context, state) {
              final rawScope = state.uri.queryParameters['scope'];
              final scopeType = rawScope == null
                  ? null
                  : MemoryScopeType.values
                        .where((v) => v.name == rawScope)
                        .firstOrNull;
              return materialPage(
                state,
                MemoriesPage(
                  initialTab: MemoryHubTab.fromName(
                    state.uri.queryParameters['tab'],
                  ),
                  initialScopeType: scopeType,
                  initialOwnerId: state.uri.queryParameters['ownerId'],
                ),
              );
            },
          ),
          GoRoute(
            path: 'extensions',
            pageBuilder: (context, state) =>
                materialPage(state, const ExtensionsPage()),
            routes: [
              GoRoute(
                path: 'skills',
                pageBuilder: (context, state) =>
                    materialPage(state, const SkillsPage()),
                routes: [
                  GoRoute(
                    path: 'import',
                    pageBuilder: (context, state) => materialPage(
                      state,
                      SkillImportPage(
                        initialMode: state.uri.queryParameters['mode'],
                      ),
                    ),
                  ),
                  GoRoute(
                    path: ':id',
                    pageBuilder: (context, state) => materialPage(
                      state,
                      SkillDetailPage(id: state.pathParameters['id']!),
                    ),
                    routes: [
                      GoRoute(
                        path: 'update',
                        pageBuilder: (context, state) => materialPage(
                          state,
                          SkillImportPage(
                            replaceId: state.pathParameters['id']!,
                            initialMode: state.uri.queryParameters['mode'],
                          ),
                        ),
                      ),
                      GoRoute(
                        path: 'resource',
                        pageBuilder: (context, state) => materialPage(
                          state,
                          SkillResourcePage(
                            id: state.pathParameters['id']!,
                            path:
                                state.uri.queryParameters['path'] ?? 'SKILL.md',
                            initialEdit:
                                state.uri.queryParameters['edit'] == '1',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              GoRoute(
                path: 'mcp',
                pageBuilder: (context, state) =>
                    materialPage(state, const McpServersPage()),
                routes: [
                  GoRoute(
                    path: 'new',
                    pageBuilder: (context, state) =>
                        materialPage(state, const McpEditPage()),
                  ),
                  GoRoute(
                    path: ':id',
                    pageBuilder: (context, state) => materialPage(
                      state,
                      McpEditPage(serverId: state.pathParameters['id']),
                    ),
                  ),
                ],
              ),
            ],
          ),
          GoRoute(
            path: 'workspaces',
            pageBuilder: (context, state) =>
                materialPage(state, const WorkspacesPage()),
            routes: [
              GoRoute(
                path: 'packages',
                pageBuilder: (context, state) =>
                    materialPage(state, const WorkspacePackagesPage()),
              ),
              GoRoute(
                path: 'terminal',
                pageBuilder: (context, state) =>
                    materialPage(state, const TerminalPage()),
              ),
              GoRoute(
                path: 'ssh',
                pageBuilder: (context, state) =>
                    materialPage(state, const SshProfilesPage()),
                routes: [
                  GoRoute(
                    path: 'new',
                    pageBuilder: (context, state) =>
                        materialPage(state, const SshProfileEditPage()),
                  ),
                  GoRoute(
                    path: ':id',
                    pageBuilder: (context, state) => materialPage(
                      state,
                      SshProfileEditPage(profileId: state.pathParameters['id']),
                    ),
                  ),
                ],
              ),
              GoRoute(
                path: ':id',
                pageBuilder: (context, state) => materialPage(
                  state,
                  WorkspaceFilesPage(
                    id: state.pathParameters['id']!,
                    path: state.uri.queryParameters['path'] ?? '.',
                    workingDirectory: state.uri.queryParameters['cwd'],
                  ),
                ),
              ),
            ],
          ),
          GoRoute(
            path: 'execution',
            pageBuilder: (context, state) =>
                materialPage(state, const ExecutionSettingsPage()),
            routes: [
              GoRoute(
                path: 'tool-rules',
                pageBuilder: (context, state) =>
                    materialPage(state, const ToolPermissionRulesPage()),
              ),
            ],
          ),
          GoRoute(
            path: 'providers',
            pageBuilder: (context, state) =>
                materialPage(state, const ProvidersPage()),
            routes: [
              GoRoute(
                path: 'new',
                pageBuilder: (context, state) =>
                    materialPage(state, const ProviderEditPage()),
              ),
              GoRoute(
                path: ':id',
                pageBuilder: (context, state) => materialPage(
                  state,
                  ProviderEditPage(profileId: state.pathParameters['id']),
                ),
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/assistants',
        pageBuilder: (context, state) =>
            materialPage(state, const AssistantsPage()),
        routes: [
          GoRoute(
            path: 'new',
            pageBuilder: (context, state) =>
                materialPage(state, const AssistantCreatePage()),
          ),
          GoRoute(
            path: ':id',
            pageBuilder: (context, state) => materialPage(
              state,
              AssistantDetailPage(assistantId: state.pathParameters['id']!),
            ),
            routes: [
              GoRoute(
                path: 'memories',
                pageBuilder: (context, state) => materialPage(
                  state,
                  AssistantMemoriesPage(
                    assistantId: state.pathParameters['id']!,
                    initialTab: AssistantMemoriesTab.fromName(
                      state.uri.queryParameters['tab'],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}
